#Requires -Version 5.1
param([ValidateSet('Tool', 'Model', 'Approval', 'Azure', 'Parallel')][string]$During = 'Tool')
$ErrorActionPreference = 'Stop'
# The test driver owns a runspace; the harness inside it runs in ConstrainedLanguage.
$testParent = (Get-Item -LiteralPath $env:TEMP -Force).FullName.TrimEnd('\')
$testRoot = Join-Path $testParent ('flint-cancel-tests-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $testRoot | Out-Null
$agentPath = Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'agent.ps1'
$childPath = Join-Path $testRoot 'child.ps1'
$pidPath = Join-Path $testRoot 'pid.txt'
Set-Content -LiteralPath $childPath -Encoding ASCII -Value @(
    'param($RequestPath)'
    '$ExecutionContext.SessionState.LanguageMode = ''ConstrainedLanguage'''
    'if ($RequestPath) { Set-Content -LiteralPath (Join-Path $PSScriptRoot ''request-path.txt'') -Value $RequestPath }'
    'if ($RequestPath) { $request = ConvertFrom-Json (Get-Content -LiteralPath $RequestPath -Raw -Encoding UTF8); if ($request.arguments.path -like ''parallel-*'') { Set-Content -LiteralPath (Join-Path $PSScriptRoot ($request.arguments.path + ''.pid'')) -Value $PID; Set-Content -LiteralPath (Join-Path $PSScriptRoot ($request.arguments.path + ''.request'')) -Value $RequestPath } }'
    ("Set-Content -LiteralPath '" + $pidPath.Replace("'", "''") + "' -Value `$PID; Start-Sleep -Seconds 60")
)
Set-Content -LiteralPath (Join-Path $testRoot 'flint.ini') -Encoding ASCII -Value @(
    '[model]'
    'endpoint = https://test.services.ai.azure.com/openai/v1/responses'
    'deployment = test-deployment'
    'context_window = 1050000'
    'reasoning_effort = medium'
    'api_key = test-api-key'
)
$driver = [powershell]::Create()
try {
    $scriptText = @'
param($AgentPath, $TestRoot, $During)
$ErrorActionPreference = 'Stop'
if ($ExecutionContext.SessionState.LanguageMode -ne 'ConstrainedLanguage') { $ExecutionContext.SessionState.LanguageMode = 'ConstrainedLanguage' }
. $AgentPath
# Flint defines no programs itself; the fixture defines kubectl as the other suites do.
function Get-FlintCoreCommandDirectory { return Join-Path (Split-Path $AgentPath -Parent) 'tests\fixtures\commands' }
Set-Location -LiteralPath $TestRoot
$script:TestRoot = $TestRoot
$session = New-AgentSession -ConfigFile (Join-Path $TestRoot 'flint.ini') -MaxParallelTools 1 -PluginDirectory (Join-Path $TestRoot 'plugins')
if ($During -eq 'Parallel') { $session.MaxParallelTools = 2; $session.WorkerPath = Join-Path $TestRoot 'child.ps1' }
if ($During -eq 'Azure') {
    $session.Azure = @{ Status = 'ready'; Account = 'user@example.com'; Tenant = 'tenant'; AccessToken = 'private-test-token'; ExpiresUtc = [datetime]::UtcNow.AddHours(1) }
}
if ($During -eq 'Approval') {
    Initialize-FlintUi $session
    $session.Ui.Live = $true
    function Resolve-FlintCommandProgram { param($Executor); return [ordered]@{ path = (Join-Path $script:TestRoot 'kubectl.exe') } }
    function Read-Host {
        param($Prompt)
        Set-Content -LiteralPath (Join-Path $script:TestRoot 'pid.txt') -Value 'approval'
        Start-Sleep -Seconds 60
        return 'n'
    }
}
if ($During -eq 'Model') {
    Initialize-FlintUi $session
    $session.Ui.Live = $true
    $session.ModelWorkerPath = Join-Path $TestRoot 'child.ps1'
} else {
function Invoke-AgentResponse {
    param($Session, $Payload)
    if ($During -eq 'Parallel') {
        return @{ status = 'completed'; output = @(foreach ($name in @('parallel-a.txt', 'parallel-b.txt', 'parallel-never.txt')) {
            @{ type = 'function_call'; call_id = $name; name = 'list_files'; arguments = (ConvertTo-Json @{ path = $name; name_filter = '*'; offset = 0 } -Compress) }
        }) }
    }
    if ($During -eq 'Azure') {
        return @{ status = 'completed'; output = @(
            @{ type = 'function_call'; call_id = 'call_1'; name = 'azure_request'; arguments = '{"method":"GET","path":"/subscriptions?api-version=2022-12-01","body":"","purpose":"List subscriptions for the cancellation fixture."}' },
            @{ type = 'function_call'; call_id = 'call_2'; name = 'azure_request'; arguments = '{"method":"GET","path":"/subscriptions?api-version=2022-12-01","body":"","purpose":"List subscriptions for the cancellation fixture."}' }
        ) }
    }
    if ($During -eq 'Approval') {
        return @{ status = 'completed'; output = @(
            @{ type = 'function_call'; call_id = 'call_1'; name = 'run_command'; arguments = '{"executor":"kubectl","arguments":["unclassified"],"purpose":"Exercise an unclassified command in the cancellation fixture."}' },
            @{ type = 'function_call'; call_id = 'call_2'; name = 'run_command'; arguments = '{"executor":"kubectl","arguments":["unclassified"],"purpose":"Exercise an unclassified command in the cancellation fixture."}' }
        ) }
    }
    return @{ status = 'completed'; output = @(
        @{ type = 'function_call'; call_id = 'call_1'; name = 'list_files'; arguments = '{"path":".","name_filter":"*","offset":0}' },
        @{ type = 'function_call'; call_id = 'call_2'; name = 'list_files'; arguments = '{"path":".","name_filter":"*","offset":0}' }
    ) }
}
}
function Invoke-FlintWorker {
    param($Session, $Name, $ToolArguments, $TimeoutSec, $CommandInvocation, $AzureAccessToken)
    if ($During -eq 'Approval') { Set-Content -LiteralPath (Join-Path $script:TestRoot 'executed.txt') -Value 'unexpected'; throw 'Worker started before approval.' }
    $executable = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $fixture = Join-Path $script:TestRoot 'child.ps1'
    Invoke-FlintProcess $executable @('-NoProfile', '-NonInteractive', '-File', ('"' + $fixture + '"')) 60 $script:TestRoot -Session $Session
}
try { Invoke-AgentTurn $session 'Read the file.' 2 | Out-Null }
finally {
    Set-Content -LiteralPath (Join-Path $TestRoot 'history.json') -Value (ConvertTo-Json -InputObject $session.History -Depth 32) -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $TestRoot 'log-path.txt') -Value $session.TrajectoryPath -Encoding UTF8
}
'@
    $null = $driver.AddScript($scriptText).AddArgument($agentPath).AddArgument($testRoot).AddArgument($During)
    $pending = $driver.BeginInvoke()
    $deadline = (Get-Date).AddSeconds(15)
    $ready = $false
    while ((Get-Date) -lt $deadline -and -not $pending.IsCompleted) {
        $ready = Test-Path -LiteralPath $pidPath
        if ($During -eq 'Parallel') { $ready = @(Get-ChildItem -LiteralPath $testRoot -Filter 'parallel-*.pid').Count -eq 2 }
        if ($ready) { break }
        Start-Sleep -Milliseconds 100
    }
    if (-not $ready) { throw ('The cancellation fixture did not start: ' + [string]$driver.Streams.Error) }
    $driver.Stop()
    try { $null = $driver.EndInvoke($pending) } catch { }
    if ($During -eq 'Approval') {
        if (Test-Path -LiteralPath (Join-Path $testRoot 'executed.txt')) { throw 'Cancelled approval executed a command.' }
        if (Test-Path -LiteralPath (Join-Path $testRoot 'permissions')) { throw 'Cancelled approval saved authorization.' }
    } elseif ($During -eq 'Parallel') {
        foreach ($marker in @(Get-ChildItem -LiteralPath $testRoot -Filter 'parallel-*.pid')) {
            $childId = [int](Get-Content -LiteralPath $marker.FullName)
            if (Get-Process -Id $childId -ErrorAction SilentlyContinue) { throw 'Cancellation left a parallel worker running.' }
            $requestPath = Get-Content -LiteralPath ($marker.FullName -replace '\.pid$', '.request')
            if ((Test-Path -LiteralPath $requestPath) -or (Test-Path -LiteralPath ($requestPath + '.result'))) { throw 'Cancellation left a parallel worker request or result file.' }
        }
        if (Test-Path -LiteralPath (Join-Path $testRoot 'parallel-never.txt.pid')) { throw 'Cancellation started a queued group.' }
    } else {
        $childId = [int](Get-Content -LiteralPath $pidPath)
        if (Get-Process -Id $childId -ErrorAction SilentlyContinue) { throw 'Cancellation left a child process running.' }
    }
    $history = ConvertFrom-Json -InputObject (Get-Content -LiteralPath (Join-Path $testRoot 'history.json') -Raw -Encoding UTF8)
    $outputs = @($history | Where-Object { $_.type -eq 'function_call_output' })
    if ($During -in @('Tool', 'Approval', 'Azure') -and $outputs.Count -ne 2) { throw 'Cancellation left unmatched tool calls.' }
    if ($During -eq 'Parallel' -and ($outputs.Count -ne 3 -or @($outputs.call_id | Select-Object -Unique).Count -ne 3)) { throw 'Parallel cancellation left missing or duplicate tool outputs.' }
    if ($During -eq 'Model') {
        $requestPath = Get-Content -LiteralPath (Join-Path $testRoot 'request-path.txt')
        $responsePath = $requestPath.Substring(0, $requestPath.Length - '.request'.Length)
        foreach ($path in @($requestPath, $responsePath, ($responsePath + '.error'))) {
            if (Test-Path -LiteralPath $path) { throw 'Model cancellation left a temporary request or response file.' }
        }
    }
    $logPath = Get-Content -LiteralPath (Join-Path $testRoot 'log-path.txt') -Encoding UTF8
    $events = @(Get-Content -LiteralPath $logPath -Encoding UTF8 | ForEach-Object { ConvertFrom-Json $_ })
    if ('cancelled' -notin $events.data.reason) { throw 'Cancellation stop reason was not recorded.' }
    $checkpoint = @($events | Where-Object { $_.event -eq 'session_checkpoint' })[-1]
    $saved = @($events | Where-Object { $_.event -eq 'history_appended' } | ForEach-Object { $_.data.items })
    if ($checkpoint.data.history_count -ne $history.Count -or $saved.Count -ne $history.Count) { throw 'Cancellation did not save the final conversation for resume.' }
    if ($During -in @('Tool', 'Approval', 'Azure') -and @($saved | Where-Object { $_.type -eq 'function_call_output' }).Count -ne 2) {
        throw 'The cancelled checkpoint lost uncertain tool results.'
    }
    Write-Host ('{0} cancellation passed (ConstrainedLanguage).' -f $During)
} finally {
    $driver.Stop(); $driver.Dispose()
    $resolved = (Resolve-Path -LiteralPath $testRoot).ProviderPath
    if ($resolved -ne $testRoot -or (Split-Path $resolved -Parent) -ne $testParent) { throw 'Refusing cleanup outside the temporary cancellation directory.' }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
