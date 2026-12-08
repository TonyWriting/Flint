function Get-FlintInstallCommit {
    param([string]$InstallRoot)
    # The commit of a git clone, read from the files git keeps instead of starting git. Null for any other installation.
    $git = Join-Path $InstallRoot '.git'
    $commit = '^[0-9a-f]{40}(?:[0-9a-f]{24})?$'
    try {
        $head = [string](Get-Content -LiteralPath (Join-Path $git 'HEAD') -TotalCount 1 -Encoding UTF8 -ErrorAction Stop)
        if ($head -cmatch $commit) { return $head }
        # Git refuses control characters, spaces and ~^:?*[\ in ref names; .. would leave the repository.
        if ($head -cnotmatch '^ref: (refs/[^\x00-\x20\x7f~^:?*\[\\]+)$' -or $head.Contains('..')) { return $null }
        $ref = $Matches[1]
        # Characters that Windows file names cannot hold leave a ref only in packed-refs.
        $loose = $false
        try { $loose = Test-Path -LiteralPath (Join-Path $git $ref.Replace('/', '\')) -PathType Leaf } catch { }
        if ($loose) {
            $value = [string](Get-Content -LiteralPath (Join-Path $git $ref.Replace('/', '\')) -TotalCount 1 -Encoding UTF8 -ErrorAction Stop)
            if ($value -cmatch $commit) { return $value }
            return $null
        }
        # git gc moves refs into packed-refs, one "<commit> <ref>" line each.
        foreach ($line in @(Get-Content -LiteralPath (Join-Path $git 'packed-refs') -Encoding UTF8 -ErrorAction Stop)) {
            $parts = ([string]$line).Split(' ')
            if ($parts.Count -eq 2 -and $parts[1] -ceq $ref -and $parts[0] -cmatch $commit) { return $parts[0] }
        }
    } catch { }
    return $null
}

function New-AgentSession {
    param(
        [string]$ConfigFile,
        [int]$RequestTimeoutSec = 300, [int]$ToolTimeoutSec = 30,
        [int]$MaxToolCalls = 80, [int]$MaxOutputTokens = 16384,
        [string]$TrajectoryDirectory, [string]$Resume, [switch]$ChooseSession,
        [switch]$NoAzure, [ValidateRange(1, 8)][int]$MaxParallelTools = 4, [string]$PluginDirectory
    )
    $root = Get-Item -LiteralPath (Get-Location).Path -Force -ErrorAction Stop
    if (-not $root.PSIsContainer -or $root.PSProvider.Name -ne 'FileSystem') { throw 'The current PowerShell location must be a filesystem directory.' }
    $config = Read-FlintConfig $ConfigFile
    if ($config.ContextWindow -le $MaxOutputTokens) { throw ('context_window in flint.ini must exceed MaxOutputTokens ({0}), which is reserved for each answer.' -f $MaxOutputTokens) }
    # Plugins add knowledge and the programs run_command may run; a plugin's program replaces one Flint defines.
    $installRoot = Split-Path $PSScriptRoot -Parent
    if (-not $PluginDirectory) { $PluginDirectory = Get-FlintPluginDirectory }
    $plugins = Read-FlintPlugins $PluginDirectory
    $commands = Get-FlintCommands (Get-FlintCoreCommandDirectory) @($plugins.loaded)
    # A program named keys would hide the Keys property of the table; PSBase reaches the table itself.
    $executors = @($commands.PSBase.Keys | Sort-Object)
    $approvals = @{ azure = @(); files = @() }
    foreach ($executor in $executors) { $approvals[$executor] = @() }
    $executorDescriptions = @{}
    foreach ($executor in $executors) { $executorDescriptions[$executor] = $commands[$executor].description }
    if (-not $TrajectoryDirectory) { $TrajectoryDirectory = Join-Path $root.FullName '.flint\trajectories' }
    $logDirectory = New-Item -ItemType Directory -Path $TrajectoryDirectory -Force -ErrorAction Stop
    Assert-FlintNoLinkInPath $logDirectory.FullName 'TrajectoryDirectory must be a filesystem directory without junctions or symlinks.'
    $saved = $null
    if ($Resume) { $saved = Read-FlintSession $Resume $logDirectory.FullName $root.FullName }
    elseif ($ChooseSession) { $saved = Select-FlintSavedSession $logDirectory.FullName $root.FullName }
    $started = [datetime]::UtcNow; $sequence = 0; $startEvent = 'session_started'; $resumedFrom = ''
    if ($saved) {
        $id = $saved.id; $logPath = $saved.trajectory_path; $resumedFrom = $saved.id
        $started = $saved.started; $sequence = $saved.event_sequence; $startEvent = 'session_resumed'
    } else {
        $id = [guid]::NewGuid().ToString('N')
        $logPath = Join-Path $logDirectory.FullName ((Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + $id + '.jsonl')
        New-Item -ItemType File -Path $logPath -ErrorAction Stop | Out-Null
    }
    $session = @{
        Id = $id; Started = $started; Root = $root.FullName
        Model = $config.Model; Effort = $config.Effort
        ApiKey = $config.ApiKey; ApiKeyHelp = $config.ApiKeyHelp; ApiEndpoint = $config.ApiEndpoint
        History = @(); Tools = @(Get-AgentTools -Executors $executors -ExecutorDescriptions $executorDescriptions); Instructions = Get-FlintInstructions -Plugins @($plugins.loaded)
        TrajectoryPath = $logPath; EventSequence = $sequence; LogFailed = $false
        EntryPath = Join-Path $installRoot 'agent.ps1'
        ResumeReady = $false; ResumedFrom = $resumedFrom
        NoAzure = [bool]$NoAzure
        Azure = @{ Initialized = $false; Status = 'unavailable'; Message = 'Azure has not been initialized. Restart Flint to initialize Azure authentication.' }
        ProtectedPaths = @($config.ConfigPath, $logDirectory.FullName)
        Plugins = @($plugins.loaded); PluginErrors = @($plugins.errors)
        Commands = $commands
        Approvals = $approvals
        RequestTimeoutSec = $RequestTimeoutSec; ToolTimeoutSec = $ToolTimeoutSec
        TurnLimit = 30
        MaxToolCalls = $MaxToolCalls; MaxParallelTools = $MaxParallelTools; MaxOutputTokens = $MaxOutputTokens
        ContextWindow = $config.ContextWindow; RequestChars = 0; LastRequestChars = $null; TrimmedChars = 0L
        HistoryLogged = 0; OmittedOutputs = @{}; ContextWarned = $false
        ModelCalls = 0; LastInputTokens = $null; LastOutputTokens = $null
        InputTokens = 0L; OutputTokens = 0L; CachedTokens = 0L
        ReasoningTokens = 0L; UsageReports = 0; CachedReported = $false; ReasoningReported = $false
        EstimatedTokens = 0
        WorkerPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'tools\Worker.ps1'
        ModelWorkerPath = Join-Path $PSScriptRoot 'ModelWorker.ps1'
    }
    # Instructions include plugin summaries. Requests do not redact them again, so they are redacted once here.
    $session.Instructions = Protect-FlintText $session $session.Instructions
    if ($saved) {
        foreach ($name in @(Get-FlintCheckpointFields)) { $session[$name] = $saved.state[$name] }
        # Current configuration and registered tools remain authoritative after restoration.
        $session.History = Protect-FlintValue $session @($saved.state.History)
        $session.HistoryLogged = @($session.History).Count
        foreach ($item in @($session.History)) {
            if ($item.type -ne 'function_call_output' -or [string]$item.call_id -cnotin $saved.omitted_call_ids) { continue }
            $placeholder = Get-FlintOmittedOutput ([string]$item.output)
            if (-not $placeholder) { throw 'The saved conversation is invalid.' }
            $session.OmittedOutputs[[string]$item.call_id] = $placeholder.output
        }
        if ($saved.model -cne $session.Model) { $session.LastInputTokens = $null; $session.LastOutputTokens = $null; $session.EstimatedTokens = 0 }
        # Current plugins and redaction can change the instructions, tools and history, so the restored request is not the
        # one the saved usage measured. The first request after a resume is estimated from its size alone.
        $session.LastRequestChars = $null; $session.TrimmedChars = 0L
    }
    # Instructions and tools are logged once per process; model requests reference them.
    $startData = @{
        root = $session.Root; model = $session.Model; language_mode = [string]$ExecutionContext.SessionState.LanguageMode
        powershell_version = [string]$PSVersionTable.PSVersion; request_timeout_sec = $RequestTimeoutSec
        tool_timeout_sec = $ToolTimeoutSec; max_tool_calls = $MaxToolCalls; max_parallel_tools = $MaxParallelTools
        context_window = $session.ContextWindow; max_output_tokens = $MaxOutputTokens; reasoning_effort = $session.Effort
        resumed_from = $resumedFrom; instructions = $session.Instructions; tools = $session.Tools
        plugins = @(Get-FlintPluginRecords $session.Plugins); plugin_errors = @($session.PluginErrors)
        commands = @(foreach ($executor in $executors) { [ordered]@{ executor = $executor; sources = @($commands[$executor].sources); rules = @($commands[$executor].rules).Count } })
    }
    # The commit is read from .git, without git itself; an installation that is not a git clone records none.
    $commit = Get-FlintInstallCommit $installRoot
    if ($commit) { $startData.flint_commit = $commit }
    Write-FlintEvent $session $startEvent $startData
    Write-FlintCheckpoint $session
    return $session
}

function Add-FlintUsage {
    param([hashtable]$Session, $Usage)
    if ($Usage -and $null -ne $Usage.input_tokens -and $null -ne $Usage.output_tokens) {
        $Session.UsageReports++
        $Session.LastInputTokens = $Usage.input_tokens; $Session.LastOutputTokens = $Usage.output_tokens
        # The request this usage measured; the next request is estimated from it plus what changed.
        $Session.LastRequestChars = $Session.RequestChars; $Session.TrimmedChars = 0L
        $Session.InputTokens += [long]$Usage.input_tokens; $Session.OutputTokens += [long]$Usage.output_tokens
        $Session.CachedTokens += [long]$Usage.input_tokens_details.cached_tokens
        $Session.ReasoningTokens += [long]$Usage.output_tokens_details.reasoning_tokens
        if ($null -ne $Usage.input_tokens_details.cached_tokens) { $Session.CachedReported = $true }
        if ($null -ne $Usage.output_tokens_details.reasoning_tokens) { $Session.ReasoningReported = $true }
    }
}

function Get-FlintMessageText {
    param($Message)
    if ($Message.content -is [string]) { return $Message.content }
    $parts = @(foreach ($part in $Message.content) {
        if ($part.type -in @('input_text', 'output_text')) { $part.text }
        elseif ($part.type -eq 'refusal') { $part.refusal }
    })
    if ($parts.Count -gt 0) { return $parts -join [Environment]::NewLine }
}

function Get-FlintCheckpointFields {
    return @('ModelCalls', 'InputTokens', 'OutputTokens', 'CachedTokens', 'ReasoningTokens',
        'UsageReports', 'CachedReported', 'ReasoningReported', 'LastInputTokens', 'LastOutputTokens', 'EstimatedTokens')
}

function Save-FlintHistory {
    param([hashtable]$Session, [switch]$BestEffort)
    # History only grows, so each item is written once and resume concatenates the appended items.
    # Items are redacted when they are added to the history.
    $history = @($Session.History)
    if ($Session.LogFailed -or $history.Count -le $Session.HistoryLogged) { return }
    $items = @($history[$Session.HistoryLogged..($history.Count - 1)])
    Write-FlintEvent $Session 'history_appended' @{ start = $Session.HistoryLogged; items = $items } -BestEffort:$BestEffort -Redacted
    if (-not $Session.LogFailed) { $Session.HistoryLogged = $history.Count }
}

function Write-FlintCheckpoint {
    param([hashtable]$Session, [switch]$BestEffort)
    $Session.ResumeReady = $false
    if ($Session.LogFailed) { return }
    Save-FlintHistory $Session -BestEffort:$BestEffort
    if ($Session.LogFailed) { return }
    $state = [ordered]@{}
    foreach ($name in @(Get-FlintCheckpointFields)) { $state[$name] = $Session[$name] }
    Write-FlintEvent $Session 'session_checkpoint' @{
        version = 3; root = $Session.Root; model = $Session.Model; history_count = $Session.HistoryLogged
        omitted_call_ids = @($Session.OmittedOutputs.Keys | Sort-Object); state = $state
    } -BestEffort:$BestEffort
    $Session.ResumeReady = -not $Session.LogFailed
}

function Resolve-FlintResumeArguments {
    param([switch]$Resume, [string]$Prompt, [string]$SessionId)
    # PowerShell needs a value after a string parameter, so -Resume is a switch and the session ID arrives as a
    # positional value: in $Prompt, or in $SessionId when -Prompt is given by name. With -Resume, the value that
    # looks like a session ID is the ID, and any other value is the question.
    if (-not $Resume) {
        if ($SessionId) { throw ("Unexpected argument '" + $SessionId + "'. Put the whole question in quotes, or resume a session with -Resume <session-id>.") }
        return @{ Id = ''; Prompt = $Prompt }
    }
    $pattern = '^[a-fA-F0-9]{4,32}$'
    $ids = @(@($Prompt, $SessionId) | Where-Object { $_ -match $pattern })
    $questions = @(@($Prompt, $SessionId) | Where-Object { $_ -and $_ -notmatch $pattern })
    if ($ids.Count -gt 1 -or $questions.Count -gt 1) { throw 'Give -Resume one session ID, or none to choose from the saved sessions, and at most one question.' }
    $start = @{ Id = ''; Prompt = '' }
    if ($ids.Count -gt 0) { $start.Id = [string]$ids[0] }
    if ($questions.Count -gt 0) { $start.Prompt = [string]$questions[0] }
    return $start
}

function Get-FlintSessionFiles {
    param([string]$Directory)
    # A trajectory name ends with -<session ID>.jsonl; the most recently active comes first.
    return @(Get-ChildItem -LiteralPath $Directory -Filter '*.jsonl' -File -ErrorAction Stop |
        Where-Object { $_.Name -match '-[a-f0-9]{32}\.jsonl$' -and -not ($_.Attributes -band 1024) } |
        Sort-Object -Property LastWriteTimeUtc -Descending)
}

function Get-FlintSessionSummary {
    param($File)
    # The questions tell sessions apart. Only their lines are parsed: the rest of a trajectory can be megabytes.
    $inputs = @(Select-String -LiteralPath $File.FullName -Pattern '"event":"user_input"' -SimpleMatch -Encoding UTF8 -ErrorAction Stop)
    if ($inputs.Count -eq 0) { return $null }
    $texts = @(foreach ($line in @($inputs[0], $inputs[-1])) {
        $text = ''
        try { $text = [string](ConvertFrom-Json -InputObject $line.Line -ErrorAction Stop).data.text } catch { }
        $text
    })
    return @{
        id = $File.Name.Substring($File.Name.Length - 38, 32).ToLowerInvariant(); last_active = $File.LastWriteTime
        asks = $inputs.Count; first = $texts[0]; last = $texts[1]
    }
}

function Read-FlintSession {
    param([string]$Id, [string]$Directory, [string]$Root)
    if ($Id -notmatch '^[a-fA-F0-9]{4,32}$') { throw 'Resume requires a session ID, as shown at exit or by -Resume; its first characters are enough when no other session starts with them.' }
    # A trajectory name ends with -<session ID>.jsonl, so a prefix is followed by hex digits up to the extension.
    $prefix = $Id.ToLowerInvariant()
    $name = '-' + $prefix + '[a-f0-9]{' + (32 - $prefix.Length) + '}\.jsonl$'
    $files = @(Get-ChildItem -LiteralPath $Directory -Filter ('*-' + $prefix + '*.jsonl') -File -ErrorAction Stop | Where-Object { $_.Name -match $name })
    if ($files.Count -eq 0) { throw "Session '$Id' was not found. Run from its original working directory, with its original -TrajectoryDirectory if configured." }
    if ($files.Count -gt 1) { throw ("Session ID '" + $Id + "' matches " + $files.Count + ' sessions. Give more of the ID.') }
    if ($files[0].Attributes -band 1024) { throw 'Session trajectories cannot be symlinks.' }
    $Id = $files[0].Name.Substring($files[0].Name.Length - 38, 32)
    $checkpoint = $null; $sequence = 0; $pending = $false; $started = $null
    $logged = @(); $history = @()
    Get-Content -LiteralPath $files[0].FullName -Encoding UTF8 -ErrorAction Stop | ForEach-Object {
        try { $event = ConvertFrom-Json -InputObject $_ -ErrorAction Stop }
        catch { throw 'The session trajectory contains invalid JSON. It cannot be resumed safely.' }
        $sequence++
        if ($event.session_id -ine $Id -or $event.sequence -ne $sequence) { throw 'The session trajectory is inconsistent. It cannot be resumed safely.' }
        if ($sequence -eq 1) { $started = ([datetime]$event.timestamp).ToUniversalTime().AddMilliseconds(-[long]$event.elapsed_ms) }
        if ($event.event -eq 'history_appended') {
            if ($event.data.start -ne $logged.Count) { throw 'The session trajectory is inconsistent. It cannot be resumed safely.' }
            $logged += @($event.data.items); $pending = $true
        } elseif ($event.event -eq 'session_checkpoint') { $checkpoint = $event.data; $history = $logged; $pending = $false }
        elseif ($event.event -in @('user_input', 'model_request', 'tool_started')) { $pending = $true }
    }
    if (-not $checkpoint -or $checkpoint.version -ne 3) { throw 'This session has no supported resume checkpoint; sessions saved by earlier Flint versions cannot be resumed. Start a new conversation.' }
    if ($pending) { throw 'The last turn has no saved checkpoint. Inspect the trajectory and verify any file changes before starting a new conversation.' }
    if ($checkpoint.root.TrimEnd('\') -ine $Root.TrimEnd('\')) { throw ("Resume this session from its original working directory: '" + $checkpoint.root + "'.") }
    if ($checkpoint.history_count -ne $history.Count) { throw 'The saved conversation is invalid.' }
    foreach ($name in @('ModelCalls', 'InputTokens', 'OutputTokens', 'CachedTokens', 'ReasoningTokens', 'UsageReports', 'EstimatedTokens')) {
        if ($null -eq $checkpoint.state.$name -or [long]$checkpoint.state.$name -lt 0) { throw 'The saved token usage is invalid.' }
    }
    if ($checkpoint.state.UsageReports -gt $checkpoint.state.ModelCalls) { throw 'The saved request count is invalid.' }
    $calls = @{}; $outputs = @{}
    foreach ($item in $history) {
        if ($item.type -eq 'function_call') {
            if (-not $item.call_id -or $calls.ContainsKey($item.call_id)) { throw 'The saved conversation has invalid tool calls.' }
            $calls[$item.call_id] = $true
        } elseif ($item.type -eq 'function_call_output') {
            if (-not $item.call_id -or -not $calls.ContainsKey($item.call_id) -or $outputs.ContainsKey($item.call_id)) { throw 'The saved conversation has invalid tool results.' }
            $outputs[$item.call_id] = $true
        }
    }
    if ($calls.Count -ne $outputs.Count) { throw 'The saved conversation has unpaired tool calls.' }
    $omitted = @($checkpoint.omitted_call_ids | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_ })
    foreach ($callId in $omitted) {
        if (-not $outputs.ContainsKey($callId)) { throw 'The saved conversation has invalid omitted outputs.' }
    }
    $state = @{ History = $history }
    foreach ($name in @(Get-FlintCheckpointFields)) { $state[$name] = $checkpoint.state.$name }
    return @{
        model = $checkpoint.model; state = $state; omitted_call_ids = $omitted
        id = $Id.ToLowerInvariant(); trajectory_path = $files[0].FullName; event_sequence = $sequence; started = $started
    }
}
