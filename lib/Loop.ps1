function Get-FlintContinuePrompt {
    return 'Continue the previous task from where it stopped. First verify the actual state of any step without a confirmed result, then carry on.'
}

function Add-FlintStopNote {
    param([hashtable]$Session, [string]$Reason)
    # The note is part of the saved conversation, so a resumed session gives the model the same facts.
    $text = 'The user stopped the previous request before it finished.'
    if ($Reason -eq 'cancelled') { $text = 'The previous request was cancelled before it finished because the user exited Flint.' }
    $text += ' Tool results with status ok are confirmed. Calls marked stopped, skipped, cancelled or interrupted have no confirmed outcome. Do not resume that work unless the user asks; when resuming, verify the actual state first.'
    $Session.History += @{ role = 'developer'; content = $text }
}

function Invoke-AgentTurn {
    param([hashtable]$Session, [string]$UserPrompt, [int]$TurnLimit = $Session.TurnLimit)
    $started = [datetime]::UtcNow
    $reason = 'cancelled'
    $detail = ''
    $calls = @(); $completed = @{}
    $progress = @{ tool_count = 0 }; $modelCount = 0
    $Session.StopRequested = $false; $Session.StopDeferred = $false; $Session.Declined = $false
    Start-FlintTurnUi $Session
    try {
        if ($Session.LogFailed) { throw 'Trajectory is unavailable. Start a new session.' }
        # Requests do not redact the history again, so a prompt containing JSON is redacted with its decoded values now.
        $safePrompt = [string](Protect-FlintValue $Session $UserPrompt)
        Write-FlintEvent $Session 'user_input' @{ text = $safePrompt; max_model_calls = $TurnLimit }
        $Session.History += @{ role = 'user'; content = $safePrompt }
        for ($turn = 0; $turn -lt $TurnLimit; $turn++) {
            if (Test-FlintStopKey $Session) { throw 'Stopped by the user.' }
            $payload = New-FlintPayload $Session
            Show-FlintActivity $Session 'Thinking'
            $Session.ModelCalls++; $modelCount++
            $response = Invoke-AgentResponse $Session $payload
            Add-FlintUsage $Session $response.usage
            # Tools below run the arguments as the model wrote them. Everything kept, shown or resent uses this redacted copy.
            $safe = Protect-FlintValue $Session $response
            if ($safe.status -eq 'incomplete' -and $safe.incomplete_details.reason -ceq 'max_output_tokens') {
                # The service returns what it wrote before the limit. The text joins the conversation so /c continues it;
                # a cut-off tool call may have incomplete arguments, so none from this response runs.
                $reason = 'output_limit'
                $partial = @($safe.output | Where-Object { $_.type -eq 'message' } | ForEach-Object { Get-FlintMessageText $_ }) -join [Environment]::NewLine
                # A typed message also marks the outputs before it as read, so context compaction can omit them.
                if ($partial) { $Session.History += [ordered]@{ type = 'message'; role = 'assistant'; content = $partial } }
                $Session.History += @{ role = 'developer'; content = 'Your previous response reached the output token limit and was cut off; tool calls in it were not run. When asked to continue, continue from where the text stopped without repeating it.' }
                $notice = 'The answer reached the output limit of {0:N0} tokens and was cut off. Send /c to continue it.' -f $Session.MaxOutputTokens
                if (-not $partial) { throw ('The response reached the output limit of {0:N0} tokens before any answer. Send /c to try again.' -f $Session.MaxOutputTokens) }
                return (Protect-FlintText $Session $partial) + [Environment]::NewLine + [Environment]::NewLine + '**' + $notice + '**'
            }
            if ($safe.status -ne 'completed') {
                throw ('Azure OpenAI did not complete the response: ' + (ConvertTo-Json -InputObject @{ status = $safe.status; error = $safe.error; incomplete_details = $safe.incomplete_details } -Depth 16 -Compress))
            }
            $nextCalls = @($response.output | Where-Object { $_.type -eq 'function_call' })
            $seen = @{}
            foreach ($item in $Session.History) { if ($item.type -eq 'function_call') { $seen[$item.call_id] = $true } }
            foreach ($call in $nextCalls) {
                if ($call.call_id -isnot [string] -or [string]::IsNullOrWhiteSpace($call.call_id) -or $seen.ContainsKey($call.call_id) -or
                    $call.name -isnot [string] -or $call.arguments -isnot [string]) { throw 'Malformed or duplicate model tool call. No tools from this response were executed.' }
                $seen[$call.call_id] = $true
            }
            $calls = $nextCalls; $completed = @{}
            # Keep opaque reasoning and every function call for stateless continuation.
            $Session.History += @($safe.output)
            if ($calls.Count -eq 0) {
                $answer = @($safe.output | Where-Object { $_.type -eq 'message' } | ForEach-Object {
                    Get-FlintMessageText $_
                }) -join [Environment]::NewLine
                if (-not $answer) { throw 'Azure OpenAI returned neither text nor tool calls.' }
                $reason = 'completed'
                return Protect-FlintText $Session $answer
            }
            for ($callIndex = 0; $callIndex -lt $calls.Count; $callIndex++) {
                $call = $calls[$callIndex]
                if (Test-FlintStopKey $Session) { throw 'Stopped by the user.' }
                if ($progress.tool_count -ge $Session.MaxToolCalls) {
                    $result = @{ status = 'skipped'; exit_code = $null; output = 'Tool-call limit reached. No action was taken.' }
                    Write-FlintEvent $Session 'tool_skipped' @{ call_id = $call.call_id; name = $call.name; result = $result }
                } else {
                    $batch = @()
                    if ($Session.MaxParallelTools -gt 1) {
                        for ($candidate = $callIndex; $candidate -lt $calls.Count -and $batch.Count -lt $Session.MaxParallelTools -and ($progress.tool_count + $batch.Count) -lt $Session.MaxToolCalls; $candidate++) {
                            if (-not (Get-FlintParallelCall $Session $calls[$candidate])) { break }
                            $batch += $calls[$candidate]
                        }
                    }
                    if ($batch.Count -gt 1) {
                        Invoke-FlintParallelTools $Session $batch $completed $progress
                        $callIndex += $batch.Count - 1
                        # Declining a sign-in the batch offered ends the turn, as for a single call.
                        if ($Session.Declined) { $reason = 'declined'; return }
                        continue
                    }
                    $progress.tool_count++
                    $result = Invoke-AgentTool $Session $call.name $call.arguments $call.call_id
                }
                Add-FlintToolOutput $Session $call.call_id $result $completed
                # The user answered n at the terminal, so the turn ends here: the next message says what to do instead,
                # without first waiting for the model to reply to the decline. Calls after it are not run.
                if ($Session.Declined) { $reason = 'declined'; return }
            }
            if ($progress.tool_count -ge $Session.MaxToolCalls) { $reason = 'tool_limit'; throw 'Tool-call limit reached. Results are retained; send /c to continue, or narrow the request.' }
        }
        $reason = 'model_limit'
        throw "Stopped after $TurnLimit model calls. Tool results are retained; send /c or another message to continue."
    } catch {
        # A user stop ends the turn normally; the session continues at the next prompt.
        if ($Session.StopRequested -and -not $Session.LogFailed) { $reason = 'interrupted'; return }
        if ($reason -eq 'cancelled') { $reason = 'error' }
        $detail = Protect-FlintText $Session $_.Exception.Message
        throw $detail
    } finally {
        # Interruption or a logging failure must not leave unmatched calls in the next request.
        foreach ($call in $calls) {
            if (-not $completed.ContainsKey($call.call_id)) {
                $result = @{ status = 'interrupted'; exit_code = $null; output = 'No confirmed tool result. Verify the actual state before repeating any write.' }
                # The parallel finalizer pairs started reads; remaining calls never started on a user stop.
                if ($reason -eq 'interrupted') { $result = @{ status = 'skipped'; exit_code = $null; output = 'Not run: the user stopped the turn before this call started.' } }
                $eventName = 'tool_interrupted'
                if ($reason -eq 'declined') {
                    $result = @{ status = 'skipped'; exit_code = $null; output = 'Not run: the user declined an earlier call in this response.' }
                    $eventName = 'tool_skipped'
                }
                Add-FlintToolOutput $Session $call.call_id $result $completed
                Write-FlintEvent $Session $eventName @{ call_id = $call.call_id; result = $result } -BestEffort
            }
        }
        $Session.TurnInterrupted = $reason -in @('interrupted', 'cancelled')
        if ($Session.TurnInterrupted) { Add-FlintStopNote $Session $reason }
        Write-FlintCheckpoint $Session -BestEffort
        Write-FlintEvent $Session 'turn_stopped' @{
            reason = $reason; message = $detail; duration_ms = Get-FlintElapsedMs $started
            model_calls = $modelCount; tool_calls = $progress.tool_count
            total_input_tokens = $Session.InputTokens; total_output_tokens = $Session.OutputTokens; total_cached_tokens = $Session.CachedTokens
            total_reasoning_tokens = $Session.ReasoningTokens
        } -BestEffort
        Stop-FlintTurnUi $Session
        $Session.StopRequested = $false; $Session.Declined = $false
        if ($reason -eq 'cancelled') { Show-FlintInterruption $Session }
        if ($reason -eq 'interrupted') { Show-FlintStopped $Session }
        if ($reason -eq 'declined') { Show-FlintDeclined $Session }
    }
}
