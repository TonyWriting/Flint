function Resolve-FlintCommandProgram {
    param([string]$Executor)
    if ($Executor -cne 'kubectl') { throw 'Unsupported command executor. Use azure_request for Azure.' }
    $command = Get-Command $Executor -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $command) { throw "$Executor was not found on PATH. Install an allowed local copy before using this tool." }
    $path = $command.Source
    if (-not $path.EndsWith('.exe', [StringComparison]::OrdinalIgnoreCase)) { throw 'Command executors must be native executables; shell wrappers are not supported.' }
    return [ordered]@{ path = $path }
}

function Get-FlintKubectlOption {
    param([string[]]$Arguments, [string]$Name)
    $found = $false; $value = $null
    for ($i = 0; $i -lt $Arguments.Count; $i++) {
        # Arguments after -- belong to the container command, not to kubectl.
        if ($Arguments[$i] -ceq '--') { break }
        $parts = $Arguments[$i] -split '=', 2
        if ($parts[0] -cne $Name) { continue }
        if ($found) { throw ('Duplicate kubectl option: ' + $Name) }
        $found = $true
        if ($parts.Count -eq 2) { $value = $parts[1] }
        else {
            $i++
            if ($i -ge $Arguments.Count) { throw ('Missing kubectl option value: ' + $Name) }
            $value = $Arguments[$i]
        }
        if (-not $value -or $value.StartsWith('-')) { throw ('Invalid kubectl option value: ' + $Name) }
    }
    return $value
}

function Test-FlintKubectlMutation {
    param([string[]]$Arguments)
    # rollout status, rollout history, auth can-i and auth whoami only read; every other listed verb changes cluster state.
    # Options before the subcommand leave it unrecognized, so the call counts as a change.
    if ($Arguments[0] -ceq 'rollout' -and $Arguments[1] -cin @('status', 'history')) { return $false }
    if ($Arguments[0] -ceq 'auth') { return $Arguments[1] -cnotin @('can-i', 'whoami') }
    return $Arguments[0] -cin @('create', 'apply', 'replace', 'patch', 'edit', 'delete', 'label', 'annotate', 'set', 'scale',
        'autoscale', 'rollout', 'expose', 'run', 'debug', 'taint', 'cordon', 'uncordon', 'drain', 'certificate')
}

function Assert-FlintKubectlMutation {
    param([string[]]$Arguments, [string[]]$GuardedResources = @())
    if ($Arguments[0].StartsWith('-')) { throw 'Put the kubectl command path before options.' }
    if ($Arguments[0] -ceq 'patch' -and ($Arguments.Count -lt 3 -or $Arguments[1].StartsWith('-'))) { throw 'Put the patch resource type and name before options.' }
    if (-not (Test-FlintKubectlMutation $Arguments)) { return }
    $context = Get-FlintKubectlOption $Arguments '--context'
    if (-not $context) { throw 'Resource changes require an explicit --context.' }
    $namespace = Get-FlintKubectlOption $Arguments '--namespace'
    # Nodes, namespaces and certificate signing requests are cluster-scoped; taint, cordon, uncordon and drain act only on nodes.
    # run and debug take a pod name rather than a resource type, and their pods are namespaced whatever the name.
    $clusterScoped = $Arguments[0] -cin @('taint', 'cordon', 'uncordon', 'drain', 'certificate') -or
        ($Arguments[0] -cnotin @('run', 'debug') -and $Arguments[1] -cin @('node', 'nodes', 'namespace', 'namespaces'))
    if (-not $namespace -and -not $clusterScoped) { throw 'Namespaced resource changes require an explicit --namespace.' }
    if ($Arguments[0] -ceq 'edit') { throw 'Interactive kubectl edit is unavailable. Read the resource, then submit an explicit patch.' }
    # Plugins name resources whose desired state is reconciled by controllers; their patches get the guarded form.
    $resource = (($Arguments[1] -split '/', 2)[0]).ToLowerInvariant()
    if ($Arguments[0] -cne 'patch' -or $resource -cnotin @($GuardedResources)) { return }
    if ($Arguments[1].Contains('/') -or $Arguments.Count -lt 3 -or $Arguments[2] -cnotmatch '^[a-z0-9][a-z0-9.-]{0,252}$') {
        throw 'Guarded patches require a resource type followed by one explicit resource name.'
    }
    # Keep the reviewed target and patch unambiguous; selectors and files cannot replace either.
    $options = @{}
    for ($i = 3; $i -lt $Arguments.Count; $i++) {
        $parts = $Arguments[$i] -split '=', 2
        if ($parts[0] -cnotin @('--context', '--namespace', '--type', '--patch', '--request-timeout') -or $options.ContainsKey($parts[0])) {
            throw 'Guarded patches accept only --context, --namespace, --type, --patch and --request-timeout.'
        }
        $options[$parts[0]] = $true
        if ($parts.Count -eq 1) { $i++; if ($i -ge $Arguments.Count) { throw 'Missing guarded patch option value.' } }
    }
    if ((Get-FlintKubectlOption $Arguments '--type') -cne 'json') { throw 'Use --type=json for guarded patches, with a resourceVersion test followed by explicit spec changes.' }
    $patch = Get-FlintKubectlOption $Arguments '--patch'
    if (-not $patch -or -not $patch.TrimStart().StartsWith('[')) { throw 'Supply a JSON Patch array through --patch.' }
    $operations = (ConvertFrom-Json -InputObject ('{"patch":' + $patch + '}') -ErrorAction Stop).patch
    if ($operations -isnot [array] -or $operations.Count -lt 2 -or $operations[0].op -cne 'test' -or
        $operations[0].path -cne '/metadata/resourceVersion' -or $operations[0].value -isnot [string] -or -not $operations[0].value) {
        throw 'Read the resource first. The first patch operation must test its current /metadata/resourceVersion.'
    }
    foreach ($operation in @($operations | Select-Object -Skip 1)) {
        if ($operation.op -cnotin @('test', 'add', 'replace', 'remove') -or $operation.path -isnot [string] -or
            -not $operation.path.StartsWith('/spec/') -or $operation.path -match '[\x00-\x1f\x7f]') {
            throw 'Guarded patches may only test, add, replace or remove fields below /spec/. Status is maintained by controllers.'
        }
    }
}

function Split-FlintCommandRead {
    param([string]$Executor, [string[]]$Arguments)
    # kubectl get and describe take several types in one call ("pods,services") or TYPE/NAME pairs. Each part
    # names one type with the same options, so the per-type rules decide, and the call is read-only only when every part is.
    $whole = @(@{ arguments = $Arguments })
    if ($Executor -cne 'kubectl' -or $Arguments.Count -lt 2 -or $Arguments[0] -cnotin @('get', 'describe')) { return $whole }
    $end = 1
    while ($end -lt $Arguments.Count -and -not $Arguments[$end].StartsWith('-')) { $end++ }
    if ($end -eq 1) { return $whole }
    $words = @($Arguments[1..($end - 1)])
    $options = @()
    if ($end -lt $Arguments.Count) { $options = @($Arguments[$end..($Arguments.Count - 1)]) }
    $groups = @()
    if ($words[0].Contains('/')) {
        # kubectl accepts TYPE/NAME pairs only on their own, so every word before the options is one pair.
        foreach ($word in $words) {
            $pair = @($word -split '/')
            if ($pair.Count -ne 2 -or -not $pair[0] -or -not $pair[1]) { return $whole }
            $group = @($groups | Where-Object { $_.type -ceq $pair[0] })
            if ($group.Count -eq 0) { $group = @(@{ type = $pair[0]; names = @() }); $groups += $group[0] }
            $group[0].names += $pair[1]
        }
    } elseif ($words[0].Contains(',')) {
        $names = @()
        if ($words.Count -gt 1) { $names = @($words[1..($words.Count - 1)]) }
        foreach ($type in ($words[0] -split ',')) {
            if (-not $type) { return $whole }
            $groups += @{ type = $type; names = $names }
        }
    } else { return $whole }
    return @(foreach ($group in $groups) { @{ arguments = @($Arguments[0], $group.type) + $group.names + $options } })
}

function New-FlintCommandInvocation {
    param([hashtable]$Session, $ToolArguments)
    Assert-FlintKubectlMutation $ToolArguments.arguments @($Session.GuardedPatchResources)
    $environment = [ordered]@{}
    foreach ($name in @('KUBECONFIG', 'KUBERNETES_MASTER')) {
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
    param([string]$Root, $ToolArguments, $Invocation, [double]$TimeoutSec, [string]$SessionId, [string[]]$GuardedResources = @())
    if (-not $Invocation -or $Invocation.executor -cne $ToolArguments.executor -or $Invocation.working_directory -cne $Root -or
        (ConvertTo-Json -InputObject @($Invocation.arguments) -Depth 8 -Compress) -cne (ConvertTo-Json -InputObject @($ToolArguments.arguments) -Depth 8 -Compress)) {
        throw 'Missing or inconsistent approved command invocation.'
    }
    Assert-FlintKubectlMutation $ToolArguments.arguments $GuardedResources
    $program = Resolve-FlintCommandProgram $ToolArguments.executor
    if ((ConvertTo-Json -InputObject $program -Depth 8 -Compress) -cne (ConvertTo-Json -InputObject $Invocation.program -Depth 8 -Compress)) {
        throw 'The command executable changed after authorization. Submit the command again.'
    }
    $arguments = @(foreach ($value in $ToolArguments.arguments) { ConvertTo-FlintNativeArgument $value })
    # Credential plugins can ask for a device-code sign-in on stderr and then wait for it. Nobody sees a hidden
    # process, so stop at that prompt and let the parent offer the sign-in in the terminal.
    # A program running inside a pod can print the same prompt for its own sign-in, so those commands are not watched.
    $signInPrompt = ''
    if ($ToolArguments.arguments[0] -cnotin @('exec', 'attach', 'run', 'debug') -and @($ToolArguments.arguments) -cnotcontains '--') {
        $signInPrompt = '(?i)\bopen the page\s+https://\S+\s+and enter the code\s+\S+'
    }
    $native = Invoke-FlintProcess -FilePath $program.path -ArgumentList $arguments -TimeoutSec $TimeoutSec -WorkingDirectory $Root -PromptPattern $signInPrompt
    if ($native.status -eq 'prompted') {
        $result = @{
            status = 'sign_in_required'; exit_code = $null; retryable = $false; duration_ms = $native.duration_ms
            output = 'kubectl stopped at an interactive sign-in prompt from its kubeconfig credential plugin. This is not a network or cluster failure. Run this call again on its own: Flint then offers the user the sign-in.'
        }
        if (Test-FlintKubectlMutation $ToolArguments.arguments) { $result.verification_required = $true; $result.outcome_unknown = $true }
        return $result
    }
    $stdout = $native.stdout.TrimEnd("`r", "`n"); $stderr = $native.stderr.TrimEnd("`r", "`n")
    $output = (@($stdout, $stderr) | Where-Object { $_ -ne '' }) -join [Environment]::NewLine
    $retryable = $native.status -eq 'error' -and $output -match '(?i)connection reset|temporarily unavailable|ServiceUnavailable|TLS handshake timeout|i/o timeout|TooManyRequests'
    $result = @{ status = $native.status; exit_code = $native.exit_code; output = $output; retryable = [bool]$retryable; duration_ms = $native.duration_ms }
    $result.capture_incomplete = $native.status -notin @('ok', 'error')
    if (Test-FlintKubectlMutation $ToolArguments.arguments) {
        $result.verification_required = $true
        $result.outcome_unknown = $native.status -ne 'ok'
    }
    if ($SessionId -and $output) {
        $resultSession = @{ Root = $Root; Id = $SessionId }
        try {
            $content = $stdout
            if (-not $content) { $content = $stderr }
            $saved = Save-FlintResult $resultSession $content -Kubernetes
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
            $result.output = 'kubectl exited with code ' + $native.exit_code + ', but its output could not be saved: ' + $_.Exception.Message + ' Query actual state before repeating a change.'
            $result.failure = Get-FlintFailureDetails $resultSession $_
        }
    }
    if ($result.capture_incomplete) { $result.truncated = $true }
    return $result
}
