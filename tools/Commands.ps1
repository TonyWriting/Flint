function Resolve-FlintCommandProgram {
    param([string]$Executor)
    # A plugin names the program and PATH decides which file runs. Only a native executable runs: cmd.exe would parse
    # the arguments of a .cmd or .bat wrapper again.
    $command = Get-Command $Executor -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $command) { throw "$Executor was not found on PATH. Install it before using this tool." }
    $path = $command.Source
    if (-not $path.EndsWith('.exe', [StringComparison]::OrdinalIgnoreCase)) { throw ($Executor + ' is ' + $path + '. Commands must be native executables; .cmd, .bat and script wrappers are not supported.') }
    return [ordered]@{ path = $path }
}

function New-FlintCommandInvocation {
    param([hashtable]$Session, $ToolArguments)
    $command = $Session.Commands[[string]$ToolArguments.executor]
    if (-not $command) { throw ('Unknown program ' + $ToolArguments.executor + '.') }
    # Variables that choose what the program acts on, such as a configuration file, belong to the approved invocation.
    $environment = [ordered]@{}
    foreach ($name in @($command.environment)) {
        $environment[$name] = [string](Get-Item -LiteralPath ('Env:' + $name) -ErrorAction SilentlyContinue).Value
    }
    return [ordered]@{
        executor = $ToolArguments.executor
        arguments = @($ToolArguments.arguments)
        program = Resolve-FlintCommandProgram $ToolArguments.executor
        working_directory = $Session.Root
        environment = $environment
    }
}

function Invoke-FlintCommand {
    param([string]$Root, $ToolArguments, $Invocation, [double]$TimeoutSec, [string]$SessionId, [string]$SignInPrompt, [switch]$ReadOnly)
    if (-not $Invocation -or $Invocation.executor -cne $ToolArguments.executor -or $Invocation.working_directory -cne $Root -or
        (ConvertTo-Json -InputObject @($Invocation.arguments) -Depth 8 -Compress) -cne (ConvertTo-Json -InputObject @($ToolArguments.arguments) -Depth 8 -Compress)) {
        throw 'Missing or inconsistent approved command invocation.'
    }
    $program = Resolve-FlintCommandProgram $ToolArguments.executor
    if ((ConvertTo-Json -InputObject $program -Depth 8 -Compress) -cne (ConvertTo-Json -InputObject $Invocation.program -Depth 8 -Compress)) {
        throw 'The command executable changed after authorization. Submit the command again.'
    }
    $arguments = @(foreach ($value in $ToolArguments.arguments) { ConvertTo-FlintNativeArgument $value })
    # A program can ask for a device-code sign-in on stderr and then wait for it. Nobody sees a hidden process, so it
    # stops at the prompt its definition names, and the parent offers the sign-in in the terminal. Arguments after --
    # go to another program, such as one in a container, whose own prompt is its output, so those calls are not watched.
    # Variable names are case-insensitive, so the watched pattern needs a name of its own.
    $watched = ''
    if (@($ToolArguments.arguments) -cnotcontains '--') { $watched = $SignInPrompt }
    $native = Invoke-FlintProcess -FilePath $program.path -ArgumentList $arguments -TimeoutSec $TimeoutSec -WorkingDirectory $Root -PromptPattern $watched
    if ($native.status -eq 'prompted') {
        $result = @{
            status = 'sign_in_required'; exit_code = $null; retryable = $false; duration_ms = $native.duration_ms
            output = $ToolArguments.executor + ' stopped at an interactive sign-in prompt. This is not a network or service failure. Run this call again on its own: Flint then offers the user the sign-in.'
        }
        if (-not $ReadOnly) { $result.verification_required = $true; $result.outcome_unknown = $true }
        return $result
    }
    $stdout = $native.stdout.TrimEnd("`r", "`n"); $stderr = $native.stderr.TrimEnd("`r", "`n")
    $output = (@($stdout, $stderr) | Where-Object { $_ -ne '' }) -join [Environment]::NewLine
    $retryable = $native.status -eq 'error' -and $output -match '(?i)connection reset|temporarily unavailable|ServiceUnavailable|TLS handshake timeout|i/o timeout|TooManyRequests'
    $result = @{ status = $native.status; exit_code = $native.exit_code; output = $output; retryable = [bool]$retryable; duration_ms = $native.duration_ms }
    $result.capture_incomplete = $native.status -notin @('ok', 'error')
    # A call outside the read-only rules may have changed something, whatever its exit code.
    if (-not $ReadOnly) {
        $result.verification_required = $true
        $result.outcome_unknown = $native.status -ne 'ok'
    }
    if ($SessionId -and $output) {
        $resultSession = @{ Root = $Root; Id = $SessionId }
        try {
            $content = $stdout
            if (-not $content) { $content = $stderr }
            $saved = Save-FlintResult $resultSession $content -CommandOutput
            foreach ($key in $saved.Keys) { $result[$key] = $saved[$key] }
            if ($stdout -and $stderr) {
                $errors = Save-FlintResult $resultSession $stderr
                $result.stderr_result_path = $errors.result_path
                $result.stderr = $errors.output
                $result.stderr_preview_truncated = $errors.preview_truncated
                # Both streams go to the model together, each redacted on its own: JSON on stdout keeps its structural
                # redaction, which the joined text would lose. Each stream also has its own saved file.
                $joined = $saved.output + [Environment]::NewLine + $errors.output
                $result.output = Get-FlintResultPreview $joined
                if ($result.output.Length -lt $joined.Length) { $result.preview_truncated = $true }
            }
        } catch {
            $result.status = 'error'; $result.retryable = $false
            $result.output = $ToolArguments.executor + ' exited with code ' + $native.exit_code + ', but its output could not be saved: ' + $_.Exception.Message + ' Query actual state before repeating a change.'
            $result.failure = Get-FlintFailureDetails $resultSession $_
        }
    }
    if ($result.capture_incomplete) { $result.truncated = $true }
    return $result
}
