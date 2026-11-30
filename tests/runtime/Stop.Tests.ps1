#Requires -Version 5.1
. (Join-Path (Split-Path $PSScriptRoot -Parent) 'TestSupport.ps1')
$Session.MaxParallelTools = 1

function Invoke-RestMethod {
    param($Method, $Uri, $Headers, $TimeoutSec, $MaximumRedirection, $ErrorAction, $ContentType, $Body, $OutFile)
    $script:Requests += @{ payload = ConvertFrom-Json $Body }
    if ($script:Responses.Count -eq 0) { throw 'Unexpected model request.' }
    $result = $script:Responses[0]
    $script:Responses = @($script:Responses | Select-Object -Skip 1)
    Set-Content -LiteralPath $OutFile -Value (ConvertTo-Json -InputObject $result -Depth 32) -Encoding UTF8
}

function Get-TestOutputs {
    $outputs = @{}
    foreach ($item in $Session.History) {
        if ($item.type -eq 'function_call_output') { $outputs[$item.call_id] = ConvertFrom-Json $item.output }
    }
    return $outputs
}

function Test-ProcessGone {
    param([int]$Id)
    # Termination is synchronous, but the process list can lag briefly.
    for ($attempt = 0; $attempt -lt 50; $attempt++) {
        if (-not (Get-Process -Id $Id -ErrorAction SilentlyContinue)) { return $true }
        Start-Sleep -Milliseconds 100
    }
    return $false
}

$script:Requests = @(); $script:Responses = @()
try {
    # The real key probe needs an interactive console; without one it must stay silent.
    Initialize-FlintUi $Session
    $Session.Ui.Live = $false
    Assert-True (-not (Test-FlintStopKey $Session)) 'Never probe keys without an interactive console.'
    $Session.Ui.Live = $true
    Assert-True (-not (Test-FlintStopKey $Session) -and -not $Session.StopRequested) 'Ignore the stop key when console input is unavailable.'

    Start-FlintTurnUi $Session
    $frame = (Show-FlintActivity $Session 'Thinking' 6>&1) | Out-String
    Assert-True ($frame.Contains('s to stop') -and $frame.Contains('Ctrl+C to exit')) 'Tell the user that s stops the running task.'
    $Session.StopRequested = $true
    $frame = (Update-FlintProgress $Session 6>&1) | Out-String
    Assert-True ($frame.Contains('Stopping after the current step')) 'Show that a stop request is pending.'
    Stop-FlintTurnUi $Session
    $Session.StopRequested = $false; $Session.Ui.Live = $false
    $help = (Show-FlintHelp 6>&1) | Out-String
    Assert-True ($help.Contains('/c, /continue') -and $help.Contains('  s ')) 'Document stopping and resuming in /help.'

    # From here on, the key probe is replaced; the turn, worker and process code stay real.
    $script:StopWhen = { param($State) $false }
    function Test-FlintStopKey {
        param([hashtable]$Session)
        if (-not $Session.StopRequested -and (& $script:StopWhen $Session)) { $Session.StopRequested = $true }
        return [bool]$Session.StopRequested
    }

    Set-Content -LiteralPath (Join-Path $WorkRoot 'note.txt') -Value 'stop fixture' -Encoding UTF8
    $read1 = @{ type = 'function_call'; call_id = 'call_1'; name = 'read_file'; arguments = '{"path":"note.txt","start_line":1,"start_column":1,"max_lines":200,"json_path":null}' }
    $read2 = @{ type = 'function_call'; call_id = 'call_2'; name = 'read_file'; arguments = '{"path":"note.txt","start_line":1,"start_column":1,"max_lines":200,"json_path":null}' }
    $script:Responses = @(New-TestResponse @($read1, $read2))
    $script:StopWhen = { param($State) @($State.History | Where-Object { $_.type -eq 'function_call_output' }).Count -ge 1 }
    $answer = Invoke-AgentTurn $Session 'Read the note twice.' 10
    $outputs = Get-TestOutputs
    Assert-True ($null -eq $answer -and $script:Requests.Count -eq 1) 'End the turn without an answer or another model request.'
    Assert-True ($outputs['call_1'].status -eq 'ok' -and $outputs['call_2'].status -eq 'skipped') 'Keep completed results and mark calls that never started as skipped.'
    $note = $Session.History[-1]
    Assert-True ($note.role -eq 'developer' -and $note.content -like '*user stopped the previous request*' -and $note.content -like '*verify the actual state*') 'Tell the model that the user stopped the turn.'
    Assert-True ($Session.TurnInterrupted -and -not $Session.StopRequested) 'Leave the session ready for the next prompt.'
    $stopped = @(Get-TestEvents | Where-Object { $_.event -eq 'turn_stopped' })[-1]
    Assert-True ($stopped.data.reason -eq 'interrupted') 'Record a user stop separately from Ctrl+C cancellation.'
    $saved = Read-FlintSession $Session.Id (Split-Path $Session.TrajectoryPath -Parent) $Session.Root
    Assert-True ($saved.state.History[-1].role -eq 'developer') 'Save the stop note in the resumable checkpoint.'
    $history = (Show-FlintHistory $Session 6>&1) | Out-String
    Assert-True ($history.Contains('Stopped before completion.')) 'Show where the conversation stopped after resume.'

    $script:StopWhen = { param($State) $false }
    $final = @{ type = 'message'; role = 'assistant'; content = @(@{ type = 'output_text'; text = 'Resumed.' }) }
    $script:Responses = @(New-TestResponse @($final))
    $answer = Invoke-AgentTurn $Session (Get-FlintContinuePrompt) 10
    $requestInput = @($script:Requests[-1].payload.input)
    Assert-True ($answer -ceq 'Resumed.' -and -not $Session.TurnInterrupted) 'Continue the stopped task in the same session.'
    Assert-True ($requestInput[-2].role -eq 'developer' -and $requestInput[-1].role -eq 'user' -and $requestInput[-1].content -like 'Continue the previous task*') 'Send the stop note before the continue request.'

    # A change in progress finishes before the stop takes effect.
    $write = @{ type = 'function_call'; call_id = 'call_3'; name = 'write_file'; arguments = '{"path":"stop.txt","content":"kept"}' }
    $read4 = @{ type = 'function_call'; call_id = 'call_4'; name = 'read_file'; arguments = '{"path":"note.txt","start_line":1,"start_column":1,"max_lines":200,"json_path":null}' }
    $script:Responses = @(New-TestResponse @($write, $read4))
    $script:StopWhen = { param($State) [bool]$State.StopDeferred }
    $answer = Invoke-AgentTurn $Session 'Write a file, then read the note.' 10
    $outputs = Get-TestOutputs
    Assert-True ($null -eq $answer -and $outputs['call_3'].status -eq 'ok' -and $outputs['call_4'].status -eq 'skipped') 'Finish an in-flight write, then stop before the next call.'
    Assert-True ((Get-Content -LiteralPath (Join-Path $WorkRoot 'stop.txt') -Raw) -ceq 'kept') 'Keep the completed write.'

    # A declined call ends the turn: the user answers next, so no model request waits on the decline.
    New-Item -ItemType Directory -Path (Join-Path $TestRoot 'outside') -Force | Out-Null
    $script:Declines = 0
    function Read-Host { param($Prompt) $script:Declines++; return 'n' }
    function Read-FlintDirectoryApproval { param($Session, $Directory, $Target, $Operation) return Read-FlintYesNo $Session }
    $outside = @{ type = 'function_call'; call_id = 'call_5'; name = 'write_file'; arguments = '{"path":"..\\outside\\declined.txt","content":"no"}' }
    $read6 = @{ type = 'function_call'; call_id = 'call_6'; name = 'read_file'; arguments = '{"path":"note.txt","start_line":1,"start_column":1,"max_lines":200,"json_path":null}' }
    $script:Responses = @(New-TestResponse @($outside, $read6))
    $script:StopWhen = { param($State) $false }
    $requestCount = $script:Requests.Count
    $screen = (& { $script:Declined = Invoke-AgentTurn $Session 'Write outside the working directory, then read the note.' 10 } 6>&1) | Out-String
    $outputs = Get-TestOutputs
    Assert-True ($null -eq $script:Declined -and $script:Requests.Count -eq ($requestCount + 1) -and $script:Declines -eq 1) 'End the turn at a declined call without another model request.'
    Assert-True ($outputs['call_5'].status -eq 'denied' -and $outputs['call_6'].status -eq 'skipped' -and $outputs['call_6'].output -like '*declined an earlier call*') ('Mark calls after the declined one as not run: ' + $outputs['call_6'].output)
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $TestRoot 'outside\declined.txt')) -and $screen.Contains('Declined. Type what Flint should do instead.')) ('Tell the user that Flint waits for the next instruction: ' + $screen)
    Assert-True ($Session.History[-1].type -eq 'function_call_output' -and -not $Session.TurnInterrupted) 'Add no stop note: the declined result already tells the model what happened.'
    Assert-True (@(Get-TestEvents | Where-Object { $_.event -eq 'turn_stopped' })[-1].data.reason -eq 'declined') 'Record that the turn ended at a decline.'
    $script:Responses = @(New-TestResponse @($final))
    $answer = Invoke-AgentTurn $Session 'Keep the file inside the working directory instead.' 10
    $requestInput = @($script:Requests[-1].payload.input)
    Assert-True ($answer -ceq 'Resumed.' -and $requestInput[-2].type -eq 'function_call_output' -and $requestInput[-2].call_id -ceq 'call_6' -and $requestInput[-1].role -eq 'user') 'Send the declined result before the next instruction.'

    # Reads and model requests stop at once and their process tree is terminated.
    # The stop arrives as soon as the sleeper reports its PID; the process timeout bounds the wait if it never starts.
    $pidPath = Join-Path $TestRoot 'sleeper.pid'
    $sleeper = Join-Path $TestRoot 'sleeper.ps1'
    Set-Content -LiteralPath $sleeper -Encoding ASCII -Value @(
        'param($RequestPath, [int]$Seconds = 60)'
        ("Set-Content -LiteralPath '" + $pidPath.Replace("'", "''") + "' -Value `$PID")
        'Start-Sleep -Seconds $Seconds'
    )
    $powerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $arguments = @('-NoProfile', '-NonInteractive', '-File', ('"' + $sleeper + '"'))
    $Session.StopRequested = $false; $Session.StopDeferred = $false
    Remove-Item -LiteralPath $pidPath -ErrorAction SilentlyContinue
    $script:StopWhen = { param($State) Test-Path -LiteralPath $script:pidPath }
    $started = [datetime]::UtcNow
    $native = Invoke-FlintProcess -FilePath $powerShell -ArgumentList $arguments -TimeoutSec 20 -WorkingDirectory $WorkRoot -Session $Session
    Assert-True ($native.status -eq 'stopped' -and ([datetime]::UtcNow - $started).TotalSeconds -lt 20) 'Stop a running read at once.'
    $sleeperId = [int](Get-Content -LiteralPath $pidPath)
    Assert-True (Test-ProcessGone $sleeperId) 'Terminate the stopped process.'

    $Session.StopRequested = $false; $Session.StopDeferred = $true
    $script:StopWhen = { param($State) $true }
    $native = Invoke-FlintProcess -FilePath $powerShell -ArgumentList ($arguments + @('-Seconds', '2')) -TimeoutSec 50 -WorkingDirectory $WorkRoot -Session $Session
    Assert-True ($native.status -eq 'ok' -and $native.exit_code -eq 0 -and $Session.StopRequested) 'Let a deferred process finish while recording the stop request.'

    $Session.Ui.Live = $true; $Session.ModelWorkerPath = $sleeper; $Session.RequestTimeoutSec = 20
    $Session.StopRequested = $false; $Session.StopDeferred = $false
    Remove-Item -LiteralPath $pidPath -ErrorAction SilentlyContinue
    $errors = @(Get-TestEvents | Where-Object { $_.event -eq 'model_error' }).Count
    $script:StopWhen = { param($State) Test-Path -LiteralPath $script:pidPath }
    $started = [datetime]::UtcNow
    Assert-Throws { Invoke-AgentResponse $Session @{ input = 'stop' } } '*Stopped by the user*'
    Assert-True (([datetime]::UtcNow - $started).TotalSeconds -lt 20) 'Stop a running model request at once.'
    Assert-True (@(Get-TestEvents | Where-Object { $_.event -eq 'model_error' }).Count -eq $errors) 'Do not record or retry a user stop as a model failure.'
    $sleeperId = [int](Get-Content -LiteralPath $pidPath)
    Assert-True (Test-ProcessGone $sleeperId) 'Terminate the stopped model worker.'
    Write-Host 'All stop tests passed.'
} finally { Remove-TestFixture }
