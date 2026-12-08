#Requires -Version 5.1
. (Join-Path (Split-Path $PSScriptRoot -Parent) 'TestSupport.ps1')
$script:Consent = 'n'; $script:Prompts = 0; $script:Executions = 0
function Resolve-FlintCommandProgram {
    param($Executor)
    return [ordered]@{ path = (Join-Path $TestRoot 'kubectl.exe') }
}
function Read-FlintCommandApproval {
    param($Session, $Invocation, $Purpose)
    $script:Prompts++
    return $script:Consent
}
function Invoke-FlintWorker {
    param($Session, $Name, $ToolArguments, $TimeoutSec, $CommandInvocation)
    $script:Executions++
    return @{ status = 'ok'; exit_code = 0; output = 'Executed'; retryable = $false }
}
function Invoke-WidgetCommand {
    param([string[]]$Tokens)
    return Invoke-TestTool run_command @{ executor = 'kubectl'; arguments = $Tokens; purpose = 'Inspect or change the scoped test widget.' }
}
try {
    $plugins = Get-FlintPluginDirectory
    $null = New-TestPlugin (Join-Path $plugins 'example')
    $null = New-TestPlugin (Join-Path $plugins 'broken') -Name 'broken' -Manifest @{ guide = 'missing.md' }
    $null = New-TestPlugin (Join-Path $plugins 'renamed') -Name 'other'
    $null = New-TestPlugin (Join-Path $plugins '.staging-0123') -Name 'staged'
    $baseTools = ConvertTo-Json -InputObject $Session.Tools -Depth 16 -Compress
    $baseInstructions = $Session.Instructions
    $script:Session = New-TestSession

    Assert-True (@($Session.Plugins).Count -eq 1 -and $Session.Plugins[0].name -ceq 'example') 'Load valid plugins and skip staging directories.'
    $errors = @($Session.PluginErrors | ForEach-Object { $_.name }) -join ','
    Assert-True ($errors -ceq 'broken,renamed') ('Report invalid and misnamed plugins without loading them: ' + $errors)
    Assert-True ((@($Session.PluginErrors | Where-Object { $_.name -ceq 'renamed' })[0].message) -like "*must match the plugin name 'other'*") 'Explain a directory and manifest name mismatch.'
    # A plugin that defines kubectl replaces Flint's own definition, rules and all.
    Assert-True ((@($Session.Commands.kubectl.sources) -join ',') -ceq 'plugin:example' -and @($Session.Commands.kubectl.rules).Count -eq 2 -and
        @($Session.Commands.kubectl.rules | Where-Object { $_.source -ceq 'plugin:example' }).Count -eq 2) 'Replace Flint''s definition of a program with the plugin''s.'
    Assert-True ((ConvertTo-Json -InputObject $Session.Tools -Depth 16 -Compress) -ceq $baseTools -and $Session.Tools.Count -eq 8) 'Keep the tool definitions when a plugin replaces a program.'
    Assert-True ($Session.Instructions.StartsWith($baseInstructions) -and $Session.Instructions.Contains('Installed plugins:') -and
        $Session.Instructions.Contains('- example 1.0.0: Fictional widgets') -and $Session.Instructions.Contains('  Guide: ' + $Session.Plugins[0].guide) -and
        $Session.Instructions.Contains('  Commands: kubectl')) 'Describe installed plugins and their programs after the fixed instructions.'
    Assert-True ($Session.Instructions.Contains('read its entire guide with read_file, continuing from next_line until it is not truncated')) 'Ask for the whole guide, whatever its length.'
    $events = @(Get-TestEvents)
    $start = @($events | Where-Object { $_.event -eq 'session_started' })[0]
    Assert-True ($start.data.plugins[0].name -ceq 'example' -and $start.data.plugins[0].commands[0].executor -ceq 'kubectl' -and $start.data.plugins[0].commands[0].rules -eq 2 -and
        $start.data.commands[0].executor -ceq 'kubectl' -and (@($start.data.commands[0].sources) -join ',') -ceq 'plugin:example' -and @($start.data.plugin_errors).Count -eq 2) 'Record the plugins and their programs in the trajectory.'
    $banner = (Show-FlintSession $Session 6>&1 | Out-String)
    Assert-True ($banner.Contains('Plugins: example 1.0.0') -and $banner.Contains("Plugin 'broken' was not loaded")) 'Show loaded and skipped plugins at startup.'
    $details = (Show-FlintSession $Session -Details 6>&1 | Out-String)
    Assert-True ($details.Contains('Plugin example 1.0.0: commands kubectl (2 read-only rules)') -and $details.Contains('Commands: kubectl from plugin example') -and $details.Contains('guide refers to')) 'Show plugin details, programs and errors in /status.'

    $read = @('get', 'widgets.example.io', '--context', 'cluster', '--namespace', 'team', '--output', 'json')
    Assert-True ((Invoke-WidgetCommand $read).status -eq 'ok' -and $Prompts -eq 0) 'Plugin rules authorize reviewed reads automatically.'
    $events = @(Get-TestEvents)
    Assert-True (@($events | Where-Object { $_.event -eq 'command_permission' -and $_.data.rule_source -ceq 'plugin:example' }).Count -eq 1) 'Attribute the automatic read to the plugin.'
    $call = @{ name = 'run_command'; arguments = ConvertTo-Json -Compress @{ executor = 'kubectl'; arguments = $read; purpose = 'Inspect the scoped widget.' } }
    $plan = Get-FlintParallelCall $Session $call
    Assert-True ($null -ne $plan -and $plan.rule_source -ceq 'plugin:example') 'Plugin reads join the parallel scheduler.'
    # Flint's own kubectl reads no longer apply: the plugin decides which calls run without approval.
    $pods = @('get', 'pods', '--context', 'cluster', '--namespace', 'team')
    Assert-True ((Invoke-WidgetCommand $pods).status -eq 'denied' -and $Prompts -eq 1) 'Ask about a call that only Flint''s replaced definition allowed.'
    $script:Prompts = 0
    $count = $Executions
    foreach ($tokens in @(
        @('get', 'widgets.example.io', '--namespace', 'team'),
        @('get', 'widgets.example.io', '--context', 'cluster', '--namespace', 'team', '--watch'),
        @('get', 'gadgets.example.io', '--context', 'cluster', '--namespace', 'team')
    )) { Assert-True ((Invoke-WidgetCommand $tokens).status -eq 'denied') 'Unreviewed shapes still need approval.' }
    Assert-True ($Executions -eq $count) 'Denied reads never execute.'

    # A change needs approval like any call outside the rules.
    $patch = @('patch', 'widgets', 'demo', '--context', 'cluster', '--namespace', 'team', '--type=merge', '--patch', '{"spec":{}}')
    $promptsBefore = $Prompts
    Assert-True ((Invoke-WidgetCommand $patch).status -eq 'denied' -and $Prompts -eq ($promptsBefore + 1) -and $Executions -eq $count) 'A change needs approval.'
    $script:Consent = 'y'
    Assert-True ((Invoke-WidgetCommand $patch).status -eq 'ok' -and $Executions -eq ($count + 1)) 'Run a change after exact approval.'
    $script:Consent = 'n'

    # Plugins that define the same program share it: each adds its rules, variables and sign-in prompt, and the first to
    # describe it describes it. A program named keys must not hide the Keys property of the table that holds the programs.
    $shared = Join-Path $TestRoot 'shared-plugins'
    $null = New-TestPlugin (Join-Path $shared 'example') -Description 'Kubernetes command-line tool.'
    $second = New-TestPlugin (Join-Path $shared 'second') -Name 'second' -Manifest @{ commands = @('permissions/kubectl.json', 'permissions/keys.json', 'permissions/helm.json') }
    Set-Content -LiteralPath (Join-Path $second 'permissions\kubectl.json') -Encoding UTF8 -Value '{"version":1,"executor":"kubectl","description":"Kubernetes CLI for gadgets.","environment":["KUBECONFIG"],"sign_in_prompt":"(?i)enter the code \\S+","rules":[{"command":["get","gadgets.example.io"],"read_only":true,"options":{}}]}'
    Set-Content -LiteralPath (Join-Path $second 'permissions\keys.json') -Encoding UTF8 -Value '{"version":1,"executor":"keys","rules":[]}'
    Set-Content -LiteralPath (Join-Path $second 'permissions\helm.json') -Encoding UTF8 -Value '{"version":1,"executor":"helm","description":"Kubernetes package manager.","rules":[]}'
    Push-Location -LiteralPath $WorkRoot
    try { $both = New-AgentSession -ConfigFile (Join-Path $TestRoot 'flint.ini') -PluginDirectory $shared } finally { Pop-Location }
    Assert-True ((@($both.Commands.kubectl.sources) -join ',') -ceq 'plugin:example,plugin:second' -and @($both.Commands.kubectl.rules).Count -eq 3 -and
        (@($both.Commands.kubectl.environment) -join ',') -ceq 'KUBECONFIG') 'Share a program that two plugins define.'
    Assert-True ((@(Get-FlintSignInPrompts $both kubectl) -join '|') -ceq '(?i)enter the code \S+' -and @(Get-FlintSignInPrompts $both keys).Count -eq 0) 'Watch for the sign-in prompts the plugins name.'
    $runTool = @($both.Tools | Where-Object { $_.name -ceq 'run_command' })[0]
    Assert-True ((@($runTool.parameters.properties.executor.enum) -join ',') -ceq 'helm,keys,kubectl' -and $both.Approvals.ContainsKey('keys') -and
        $both.Instructions.Contains('  Commands: kubectl, keys, helm') -and
        (Format-FlintSessionCommands $both) -ceq 'helm from plugin second; keys from plugin second; kubectl from plugin example, plugin second') 'Offer every program the plugins define.'
    # A program without a description is still offered; a shared one keeps the first plugin's description.
    Assert-True ($runTool.parameters.properties.executor.description -ceq ('Program to run, as named by an installed plugin.' + "`n" + 'helm: Kubernetes package manager.' + "`n" + 'kubectl: Kubernetes command-line tool.')) ('Describe each program next to its name: ' + $runTool.parameters.properties.executor.description)
    $keysCall = @{ name = 'run_command'; arguments = ConvertTo-Json -Compress @{ executor = 'keys'; arguments = @('list'); purpose = 'List the keys.' } }
    Assert-True ($null -eq (Get-FlintParallelCall $both $keysCall) -and (ConvertTo-FlintToolArguments run_command $keysCall.arguments @($both.Commands.PSBase.Keys)).executor -ceq 'keys') 'Accept a program named keys.'
    # The worker gets the sign-in prompt and whether the call is read-only, outside the approval signature.
    $parsed = @{ executor = 'kubectl'; arguments = @('get', 'gadgets.example.io') }
    $invocation = New-FlintCommandInvocation $both $parsed
    $worker = New-FlintWorkerRequest $both run_command $parsed -TimeoutSec 5 -CommandInvocation $invocation -ReadOnly
    try {
        $request = ConvertFrom-Json (Get-Content -LiteralPath $worker.request_path -Raw -Encoding UTF8)
        Assert-True ((@($request.sign_in_prompts) -join '|') -ceq '(?i)enter the code \S+' -and $request.read_only -and $null -eq $request.command_invocation.sign_in_prompts -and
            @($request.command_invocation.environment.PSObject.Properties.Name) -contains 'KUBECONFIG') 'Send the sign-in prompt and the read-only flag to the worker, outside the approval signature.'
    } finally { Remove-FlintWorkerRequest $worker }
    Assert-True (@(Get-AgentTools).name -notcontains 'run_command' -and @(Get-AgentTools -Executors @('kubectl')).name -contains 'run_command') 'Offer run_command only when a program is defined.'

    $guide = Invoke-FlintFileTool $Session.Root read_file @{ path = $Session.Plugins[0].guide; start_line = 1; start_column = 1; max_lines = 50 } $Session.ProtectedPaths -SessionId $Session.Id
    Assert-True ($guide.status -eq 'ok' -and $guide.output.Contains('reconciled by the example controller')) 'The model can read the plugin guide named in its instructions.'

    # A resumed conversation uses the plugins installed now and keeps its history as saved.
    Write-FlintCheckpoint $Session
    $historyCount = @($Session.History).Count
    $null = New-TestPlugin (Join-Path $plugins 'example') -Version '1.1.0'
    $null = New-TestPlugin (Join-Path $plugins 'extra') -Name 'extra'
    $changed = New-TestSession -Resume $Session.Id
    Assert-True ($changed.Instructions.Contains('- example 1.1.0:') -and $changed.Instructions.Contains('- extra 1.0.0:') -and @($changed.History).Count -eq $historyCount) 'Resumed sessions use the plugins installed now.'

    $old = New-TestSession
    Write-FlintEvent $old 'session_checkpoint' @{ version = 2; root = $old.Root; model = $old.Model; history_count = 0; omitted_call_ids = @(); state = @{} }
    Assert-Throws { New-TestSession -Resume $old.Id } '*earlier Flint versions*'

    # Plugin summaries reach the instructions, which requests do not redact again.
    $null = New-TestPlugin (Join-Path $plugins 'leaky') -Name 'leaky' -Manifest @{ summary = 'Leaky widgets. password=hunter2' }
    $leaky = New-TestSession
    $sent = ConvertTo-Json -InputObject (New-FlintPayload $leaky) -Depth 64 -Compress
    Assert-True ($leaky.Instructions.Contains('- leaky 1.0.0: Leaky widgets. password="[redacted]"') -and -not $sent.Contains('hunter2')) 'Redact plugin summaries in the instructions once per session.'
    Write-Host 'All plugin loading tests passed.'
} finally { Remove-TestFixture }
