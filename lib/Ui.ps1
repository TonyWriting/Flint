function Show-FlintSession {
    param([hashtable]$Session, [switch]$Details)
    Initialize-FlintUi $Session
    Clear-FlintProgress $Session
    Write-Host ''
    Write-FlintColoredText (Protect-FlintText $Session ('Flint  {0}  ({1})' -f $Session.Model, $Session.Effort)) $Session -Color Yellow
    Write-Host (Protect-FlintText $Session $Session.Root) -ForegroundColor DarkGray
    $plugins = @($Session.Plugins | Where-Object { $_ } | ForEach-Object { $_.name + ' ' + $_.version })
    if ($plugins.Count -gt 0) { Write-Host ('Plugins: ' + ($plugins -join ', ')) -ForegroundColor DarkGray }
    if (-not $Details) {
        foreach ($failure in @($Session.PluginErrors | Where-Object { $_ })) { Write-Host ("Plugin '" + $failure.name + "' was not loaded. /status shows why.") -ForegroundColor Yellow }
    }
    if ($Session.ResumedFrom) { Write-Host 'Conversation restored. Send a message to continue.' -ForegroundColor DarkGray }
    if (-not $Details) { Write-Host 'Type a message. /help for commands.' -ForegroundColor DarkGray; return }
    $lastInput = 'not reported'
    if ($null -ne $Session.LastInputTokens) { $lastInput = [string]$Session.LastInputTokens }
    $signIn = ''
    if ($Session.Azure.Provider) { $signIn = Get-FlintAzureProviderName $Session }
    foreach ($line in @(
        ('Azure: ' + $Session.Azure.Status), ('Azure sign-in: ' + $signIn), ('Azure account: ' + $Session.Azure.Account), ('Azure tenant: ' + $Session.Azure.Tenant),
        ('Context: about {0:N0} of {1:N0} input tokens ({2:N0}-token window, {3:N0} reserved for the answer); omitted tool outputs: {4}' -f $Session.EstimatedTokens, ($Session.ContextWindow - $Session.MaxOutputTokens), $Session.ContextWindow, $Session.MaxOutputTokens, $Session.OmittedOutputs.Count),
        ('Last API input tokens: ' + $lastInput), ('Model calls: ' + $Session.ModelCalls),
        ('Tool concurrency: ' + $Session.MaxParallelTools),
        ('Commands: ' + (Format-FlintSessionCommands $Session)),
        ('Session tokens: in {0}, out {1}, cached {2}' -f $Session.InputTokens, $Session.OutputTokens, $Session.CachedTokens),
        ('Trajectory: ' + $Session.TrajectoryPath)
    )) { Write-FlintColoredText (Protect-FlintText $Session $line) $Session }
    foreach ($plugin in @($Session.Plugins | Where-Object { $_ })) {
        $line = 'Plugin ' + $plugin.name + ' ' + $plugin.version + ': commands ' + (Format-FlintCommandList $plugin.commands)
        if ($plugin.source) {
            $line += '; source ' + $plugin.source.source
            if ($plugin.source.commit) { $line += ' at ' + $plugin.source.commit }
            if ($plugin.source.installed_at) { $line += '; installed ' + $plugin.source.installed_at }
        }
        Write-FlintColoredText (Protect-FlintText $Session $line) $Session
    }
    foreach ($failure in @($Session.PluginErrors | Where-Object { $_ })) {
        Write-Host (Protect-FlintText $Session ("Plugin '" + $failure.name + "' was not loaded: " + $failure.message)) -ForegroundColor Yellow
    }
}

function Format-FlintSessionCommands {
    param([hashtable]$Session)
    # Each program names where its definition comes from: Flint itself, or the plugins that define it.
    $parts = @(foreach ($executor in @($Session.Commands.PSBase.Keys | Sort-Object)) {
        $sources = @(@($Session.Commands[$executor].sources) | ForEach-Object { $_ -replace '^plugin:', 'plugin ' })
        $executor + ' from ' + ($sources -join ', ')
    })
    if ($parts.Count -eq 0) { return 'none' }
    return $parts -join '; '
}

function Show-FlintHelp {
    Write-Host ''
    Write-Host '  /status        Session details and trajectory path'
    Write-Host '  /c, /continue  Continue the task that was stopped'
    Write-Host '  /exit          Exit Flint'
    Write-Host '  s              While Flint works: stop the task and keep the conversation' -ForegroundColor DarkGray
    Write-Host '  Ctrl+C         Stop and exit; save the conversation' -ForegroundColor DarkGray
}

function Format-FlintCommandArgument {
    param([AllowEmptyString()][string]$Text)
    # An argument as the user would type it in PowerShell. One that is empty, or holds a space or a character PowerShell
    # interprets, such as $ or a quote, is single-quoted with its quotes doubled, so distinct arguments display differently.
    if ($Text -cmatch '^[^\s''"`$;&|<>(){},\u2018-\u201E]+$' -and $Text -cnotmatch '^[@#]') { return $Text }
    return "'" + ($Text -replace '([''\u2018-\u201B])', '$1$1') + "'"
}

function Get-FlintCommandText {
    param($ToolArguments)
    # The command as the user would type it, cut short when long, such as a patch.
    $words = @([string]$ToolArguments.executor) + @(foreach ($argument in @($ToolArguments.arguments)) { Format-FlintCommandArgument ([string]$argument) })
    $command = $words -join ' '
    if ($command.Length -gt 200) { $command = $command.Substring(0, 197) + '...' }
    return $command
}

function Read-FlintJsonNode {
    param([hashtable]$State, [int]$Depth)
    # One value of the token list, as its span in the text; a container also holds its members' spans.
    if ($Depth -gt 64) { throw 'JSON is nested too deeply to lay out.' }
    $token = $State.tokens[$State.next]
    if ($null -eq $token) { throw 'Incomplete JSON.' }
    $State.next++
    $node = @{ start = $token.Index; end = $token.Index + $token.Length; members = $null }
    if ($token.Value -cin @('[', '{')) {
        $close = ']'
        if ($token.Value -ceq '{') { $close = '}' }
        $node.members = @()
        if ($State.tokens[$State.next].Value -ceq $close) { $token = $State.tokens[$State.next]; $State.next++ }
        else {
            while ($true) {
                $memberStart = $State.tokens[$State.next].Index
                if ($close -ceq '}') {
                    if ($State.tokens[$State.next].Value -cnotmatch '^".*"$' -or $State.tokens[$State.next + 1].Value -cne ':') { throw 'Expected a property name.' }
                    $State.next += 2
                }
                $value = Read-FlintJsonNode $State ($Depth + 1)
                $node.members += @{ start = $memberStart; value = $value }
                $token = $State.tokens[$State.next]; $State.next++
                if ($token.Value -ceq ',') { continue }
                if ($token.Value -ceq $close) { break }
                throw 'Expected a comma or the end of the container.'
            }
        }
        $node.end = $token.Index + 1
    } elseif ($token.Value -cnotmatch '^(?:".*"|true|false|null|-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?)$') { throw 'Unexpected JSON token.' }
    return $node
}

function Format-FlintJsonNode {
    param([hashtable]$State, [hashtable]$Node, [string]$Indent, [string]$Prefix, [string]$Suffix, [switch]$Outer)
    $line = $Indent + $Prefix + $State.text.Substring($Node.start, $Node.end - $Node.start) + $Suffix
    # A container stays on one line when it fits, or when it holds only plain values; the outermost one always lists its members.
    if ($null -eq $Node.members -or $Node.members.Count -eq 0) { return $line }
    $nested = @($Node.members | Where-Object { $null -ne $_.value.members }).Count -gt 0
    if (-not $Outer -and ($line.Length -le 100 -or -not $nested)) { return $line }
    $Indent + $Prefix + $State.text[$Node.start]
    $last = $Node.members.Count - 1
    for ($i = 0; $i -le $last; $i++) {
        $member = $Node.members[$i]
        $comma = ''
        if ($i -lt $last) { $comma = ',' }
        # The name and colon of an object member, as written.
        Format-FlintJsonNode $State $member.value ($Indent + '  ') $State.text.Substring($member.start, $member.value.start - $member.start) $comma
    }
    $Indent + $State.text[$Node.end - 1] + $Suffix
}

function Get-FlintJsonLines {
    param([string]$Text)
    # JSON laid out as written: line breaks go only between members, so each line holds the exact text the command
    # receives, quotes and escapes included. Returns nothing when the text is not JSON: a string with an escape JSON does
    # not define is split into tokens the parser rejects.
    if ($Text -notmatch '^\s*[[{]') { return }
    $string = '"(?:[^"\\\x00-\x1f]|\\["\\/bfnrt]|\\u[0-9a-fA-F]{4})*"'
    $state = @{ text = $Text; next = 0; tokens = @([regex]::Matches($Text, $string + '|[\[\]{},:]|[^\s\[\]{},:"]+|\S')) }
    try {
        $node = Read-FlintJsonNode $state 0
        if ($state.next -lt $state.tokens.Count) { return }
    } catch { return }
    Format-FlintJsonNode $state $node '  ' '' '' -Outer
}

function Get-FlintApprovalCommandLines {
    param([string]$Executor, [string[]]$Arguments)
    # Quoting JSON inside the command line escapes every quote in it, so JSON arguments, such as a patch, are listed
    # below the command under their option name, and the command line marks their place.
    $words = @($Executor); $blocks = @()
    for ($i = 0; $i -lt $Arguments.Count; $i++) {
        $argument = $Arguments[$i]; $option = $null; $json = $argument
        if ($argument -cmatch '^(--?[A-Za-z][A-Za-z0-9-]*)=(.*)$') { $option = $Matches[1]; $json = $Matches[2] }
        $lines = @(Get-FlintJsonLines $json)
        if ($lines.Count -eq 0) { $words += Format-FlintCommandArgument $argument; continue }
        $label = $option
        if (-not $label -and $i -gt 0 -and $Arguments[$i - 1] -cmatch '^--?[A-Za-z][A-Za-z0-9-]*$') { $label = $Arguments[$i - 1] }
        if (-not $label) { $label = 'Argument ' + ($i + 1) }
        if ($option) { $words += $option + '=<JSON below>' } else { $words += '<JSON below>' }
        $blocks += @($label + ':') + $lines
    }
    @('Command: ' + ($words -join ' ')) + $blocks
}

function Get-FlintDisplayPath {
    param([string]$Root, [string]$Path)
    # A path inside the working directory is shown relative to it, as the user would type it there. The model
    # and the trajectory keep the path as given.
    $full = $Path.Replace('/', '\')
    $directory = $Root.TrimEnd('\')
    if (-not $directory -or $full -notmatch '^[A-Za-z]:\\') { return $Path }
    if ($full.TrimEnd('\') -ieq $directory) { return '.' }
    if ($full.StartsWith($directory + '\', [StringComparison]::OrdinalIgnoreCase)) { return $full.Substring($directory.Length + 1) }
    return $Path
}

function Get-FlintToolLabel {
    param([string]$Name, $ToolArguments, [switch]$Completed, [string]$Root)
    $path = Get-FlintDisplayPath $Root ([string]$ToolArguments.path)
    switch ($Name) {
        'read_file' {
            if (-not $Completed) { return 'Reading file' }
            if ($ToolArguments.json_path) { return 'Read ' + $path + ' at ' + $ToolArguments.json_path }
            return 'Read ' + $path
        }
        'list_files' { if ($Completed) { return 'Listed files in ' + $path }; return 'Listing files' }
        'search_text' { if ($Completed) { return 'Searched ' + $path }; return 'Searching text' }
        'write_file' { if ($Completed) { return 'Wrote ' + $path }; return 'Writing file' }
        'edit_file' { if ($Completed) { return 'Edited ' + $path }; return 'Editing file' }
        'create_directory' { if ($Completed) { return 'Directory ready: ' + $path }; return 'Creating directory' }
        'run_command' { if ($Completed) { return 'Ran ' + (Get-FlintCommandText $ToolArguments) }; return 'Running ' + $ToolArguments.executor }
        'azure_request' { if ($Completed) { return 'Azure ' + $ToolArguments.method + ' ' + $ToolArguments.path }; return 'Azure ' + $ToolArguments.method }
        default { return $Name }
    }
}

function Show-FlintToolResult {
    param([hashtable]$Session, [string]$Name, $ToolArguments, $Result)
    Clear-FlintProgress $Session
    if ($Name -ceq 'run_command' -and $ToolArguments.executor) {
        # Each argument is redacted, JSON by its structure, before the command is quoted or cut short, so a cut never
        # leaves part of a credential that the line's own redaction no longer recognizes.
        # Protect-FlintValue returns an array as one item, so the assignment keeps it flat.
        $safeArguments = Protect-FlintValue $Session @($ToolArguments.arguments) -Untrusted
        $ToolArguments = @{ executor = $ToolArguments.executor; arguments = $safeArguments }
    }
    if ($Result.status -eq 'ok') {
        $label = Get-FlintToolLabel $Name $ToolArguments -Completed -Root $Session.Root
        if ($Result.truncated) { $label += ' (output truncated)' }
        Write-Host (Protect-FlintText $Session ('  ' + [char]0x2022 + ' ' + $label)) -ForegroundColor DarkGray
    } elseif ($Result.status -eq 'pending') {
        Write-Host (Protect-FlintText $Session ('  Azure operation pending: ' + $Result.operation_status)) -ForegroundColor Yellow
        if ($Result.poll_after_utc) { Write-Host ('    Next status check: ' + $Result.poll_after_utc) -ForegroundColor DarkGray }
        else { Write-Host '    Completion is unconfirmed. Verify the resource state.' -ForegroundColor DarkGray }
    } else {
        $detail = (Protect-FlintText $Session $Result.output) -replace '\s+', ' '
        if ($Result.stderr) { $detail = $Result.stderr }
        if ($Result.operation_message) { $detail = $Result.operation_message }
        if ($Result.service_error.message) { $detail = $Result.service_error.code + ': ' + $Result.service_error.message }
        $detail = (Protect-FlintText $Session $detail) -replace '\s+', ' '
        if ($detail.Length -gt 240) { $detail = $detail.Substring(0, 237) + '...' }
        $label = $Name + ': ' + $Result.status
        if ($Name -ceq 'run_command' -and $ToolArguments.executor) { $label = (Get-FlintCommandText $ToolArguments) + ': ' + $Result.status }
        if ($null -ne $Result.http_status) { $label += ' (HTTP ' + $Result.http_status + ')' }
        if ($null -ne $Result.exit_code -and $Result.exit_code -ne 0) { $label += ' (exit ' + $Result.exit_code + ')' }
        Write-Host (Protect-FlintText $Session ('  ! ' + $label)) -ForegroundColor Yellow
        if ($detail) { Write-Host ('    ' + $detail) -ForegroundColor DarkGray }
    }
    if ($Result.result_path) { Write-Host (Protect-FlintText $Session ('    Saved response: ' + (Get-FlintDisplayPath $Session.Root $Result.result_path))) -ForegroundColor DarkGray }
}

function Show-FlintContextTrimmed {
    param([hashtable]$Session, [int]$Count, [long]$Before, [long]$After)
    Clear-FlintProgress $Session
    Write-Host ('  ' + [char]0x2022 + (' Context trimmed: {0} earlier tool outputs omitted' -f $Count)) -ForegroundColor DarkGray
    Write-Host ('    Request about {0:N0} to {1:N0} input tokens; saved results remain readable.' -f $Before, $After) -ForegroundColor DarkGray
}

function Show-FlintContextNearLimit {
    param([hashtable]$Session, [long]$Tokens, [long]$Budget)
    Clear-FlintProgress $Session
    Write-Host '  ! Context is nearly full even after trimming earlier tool outputs.' -ForegroundColor Yellow
    Write-Host ('    Request about {0:N0} of {1:N0} input tokens. Finish this task, then start a new Flint session for the next one.' -f $Tokens, $Budget) -ForegroundColor DarkGray
}

function Show-FlintAnswer {
    param([hashtable]$Session, [string]$Text)
    Clear-FlintProgress $Session
    Write-Host ''
    Write-FlintColoredText 'Flint' $Session -Color Yellow
    Write-FlintMarkdown $Text $Session
}

function Show-FlintHistory {
    param([hashtable]$Session)
    $calls = @{}
    foreach ($item in $Session.History) {
        if ($item.type -eq 'function_call') {
            $calls[$item.call_id] = $item
        } elseif ($item.type -eq 'function_call_output' -and $calls.ContainsKey($item.call_id)) {
            $call = $calls[$item.call_id]
            $arguments = @{}
            try { $arguments = ConvertFrom-Json -InputObject $call.arguments -ErrorAction Stop } catch { }
            try { $result = ConvertFrom-Json -InputObject $item.output -ErrorAction Stop }
            catch { $result = @{ status = 'error'; output = 'Saved tool result is unavailable.'; exit_code = $null } }
            Show-FlintToolResult $Session $call.name $arguments $result
        } elseif ($item.role -in @('user', 'assistant') -and $item.type -in @($null, 'message')) {
            $text = Get-FlintMessageText $item
            if (-not $text) { continue }
            if ($item.role -eq 'user') {
                Write-Host ''
                $prefix = '> '
                foreach ($line in ((Protect-FlintText $Session $text) -split '\r?\n')) {
                    Write-FlintColoredText ($prefix + $line) $Session -Color Green
                    $prefix = '  '
                }
            } else { Show-FlintAnswer $Session $text }
        } elseif ($item.role -eq 'developer') {
            # Flint adds developer notes only when a turn stops early.
            Write-Host '  Stopped before completion.' -ForegroundColor Yellow
        }
    }
}

function Get-FlintShortText {
    param([string]$Text, [int]$Width)
    # One line of at most $Width terminal cells; a longer text ends with an ellipsis.
    $Text = ((Protect-FlintText $null $Text) -replace '[\s\x00-\x1f\x7f]+', ' ').Trim()
    if ((Get-FlintDisplayWidth $Text) -le $Width) { return $Text }
    $short = ''; $used = 0
    foreach ($unit in @(Get-FlintDisplayUnits $Text)) {
        if ($used + $unit.Width -gt $Width - 1) { break }
        $short += $unit.Text; $used += $unit.Width
    }
    return $short + [char]0x2026
}

function Format-FlintSessionTime {
    param([datetime]$Time)
    $today = (Get-Date).Date
    $clock = '{0:D2}:{1:D2}' -f $Time.Hour, $Time.Minute
    if ($Time.Date -eq $today) { return 'today ' + $clock }
    if ($Time.Date -eq $today.AddDays(-1)) { return 'yesterday ' + $clock }
    if ($Time.Year -eq $today.Year) { return ('{0:D2}-{1:D2} ' -f $Time.Month, $Time.Day) + $clock }
    return '{0:D4}-{1:D2}-{2:D2}' -f $Time.Year, $Time.Month, $Time.Day
}

function Show-FlintSessionTable {
    param([hashtable]$Ui, [object[]]$Sessions)
    $rows = @(@{ Cells = @('#', 'ID', 'Last active', 'Asks', 'Conversation') })
    foreach ($entry in $Sessions) {
        $rows += @{ Cells = @([string]$entry.number, $entry.id.Substring(0, 8), (Format-FlintSessionTime $entry.last_active), [string]$entry.asks, '') }
    }
    # The questions are cut to one line each, in the width the other columns leave.
    $used = 3 * 5 + 1
    for ($c = 0; $c -lt 4; $c++) {
        $width = 2
        foreach ($row in $rows) { if ($row.Cells[$c].Length -gt $width) { $width = $row.Cells[$c].Length } }
        $used += $width
    }
    $width = (Get-FlintTerminalWidth) - 1 - $used
    if ($width -lt 12) { $width = 12 }
    for ($r = 1; $r -lt $rows.Count; $r++) {
        $entry = $Sessions[$r - 1]
        $runs = @(@{ Text = (Get-FlintShortText $entry.first $width); Color = 'Gray'; Link = '' })
        # The latest question shows where the session stopped.
        if ($entry.asks -gt 1) {
            $runs += @{ Text = ''; Color = 'Gray'; Link = ''; Break = $true }
            $runs += @{ Text = (Get-FlintShortText ('Last: ' + $entry.last) $width); Color = 'DarkGray'; Link = '' }
        }
        $rows[$r].Cells[4] = @{ Runs = $runs }
    }
    Write-FlintTable $rows @('right', 'left', 'left', 'right', 'left') $Ui
}

function Select-FlintSavedSession {
    param([string]$Directory, [string]$Root)
    # Lists the saved sessions of this working directory, ten at a time, and returns the chosen saved session,
    # or $null to start a new one. A session without a question has nothing to resume and is not listed.
    $ui = @{}
    Initialize-FlintUi $ui
    $files = @(Get-FlintSessionFiles $Directory)
    $listed = @(); $scanned = 0; $more = $true
    while ($true) {
        if ($more) {
            $more = $false
            $page = @()
            while ($page.Count -lt 10 -and $scanned -lt $files.Count) {
                $entry = Get-FlintSessionSummary $files[$scanned]
                $scanned++
                if ($entry) { $entry.number = $listed.Count + $page.Count + 1; $page += $entry }
            }
            if ($listed.Count -eq 0 -and $page.Count -eq 0) {
                Write-Host 'No saved sessions in this working directory. Starting a new session.' -ForegroundColor DarkGray
                return $null
            }
            if ($page.Count -eq 0) { Write-Host 'No more sessions.' -ForegroundColor DarkGray }
            else {
                if ($listed.Count -eq 0) { Write-Host 'Saved sessions in this working directory, most recent first:' -ForegroundColor DarkGray }
                Show-FlintSessionTable $ui $page
                $listed += $page
            }
        }
        $hint = 'Number or ID to resume'
        if ($scanned -lt $files.Count) { $hint += ', m for more' }
        Write-FlintColoredText ($hint + ', Enter for a new session: ') $ui -Color Green -NoNewline
        $answer = Read-Host
        $choice = ([string]$answer).Trim()
        if (-not $choice) {
            Write-Host 'Starting a new session.' -ForegroundColor DarkGray
            return $null
        }
        if ($choice -ieq 'm') {
            if ($scanned -lt $files.Count) { $more = $true } else { Write-Host 'No more sessions.' -ForegroundColor DarkGray }
            continue
        }
        # A session that cannot be resumed says why, and the list stays open for another choice. The reason can quote
        # the trajectory, so it is shown without terminal controls.
        try { return Read-FlintSession (Get-FlintSessionChoice $choice $listed) $Directory $Root }
        catch { Write-Host (Protect-FlintText $null $_.Exception.Message) -ForegroundColor Yellow }
    }
}

function Get-FlintSessionChoice {
    param([string]$Choice, [object[]]$Listed)
    # A number within the list chooses its row, however long the list. A session ID has at least 4 characters, so
    # a shorter number outside the list is a mistyped row; any other answer is read as an ID.
    if ($Choice -match '^\d{1,9}$' -and [int]$Choice -ge 1 -and [int]$Choice -le $Listed.Count) { return $Listed[[int]$Choice - 1].id }
    if ($Choice -match '^\d{1,3}$') { throw ('Type a number from 1 to ' + $Listed.Count + '.') }
    return $Choice
}

function Show-FlintError {
    param([hashtable]$Session, [string]$Message)
    Clear-FlintProgress $Session
    Write-Host (Protect-FlintText $Session ('Error: ' + $Message)) -ForegroundColor Red
}

function Show-FlintExit {
    param([hashtable]$Session)
    Clear-FlintProgress $Session
    Write-Host ''
    $missing = $Session.ModelCalls - $Session.UsageReports
    if ($Session.ModelCalls -gt 0 -and $Session.UsageReports -eq 0) { $summary = 'Token usage: not reported' }
    else {
        $summary = 'Token usage: total={0:N0} input={1:N0}' -f ($Session.InputTokens + $Session.OutputTokens), $Session.InputTokens
        if ($Session.CachedReported) { $summary += ' (cached={0:N0})' -f $Session.CachedTokens }
        $summary += ' output={0:N0}' -f $Session.OutputTokens
        if ($Session.ReasoningReported) { $summary += ' (reasoning={0:N0})' -f $Session.ReasoningTokens }
    }
    if ($missing -gt 0) { $summary += '; {0} request(s) without reported usage' -f $missing }
    Write-Host $summary -ForegroundColor DarkGray
    if (-not $Session.ResumeReady -or $Session.LogFailed) {
        Write-Host 'The latest conversation could not be saved for continuation.' -ForegroundColor Yellow
        return
    }
    $command = "& '" + $Session.EntryPath.Replace("'", "''") + "' -Resume " + $Session.Id
    if ($Session.NoAzure) { $command += ' -NoAzure' }
    $directory = Split-Path $Session.TrajectoryPath -Parent
    if ($directory -ine (Join-Path $Session.Root '.flint\trajectories')) { $command += " -TrajectoryDirectory '" + $directory.Replace("'", "''") + "'" }
    foreach ($option in @(
        @{ Name = 'MaxTurns'; Value = $Session.TurnLimit; Default = 30 },
        @{ Name = 'MaxOutputTokens'; Value = $Session.MaxOutputTokens; Default = 16384 },
        @{ Name = 'MaxToolCalls'; Value = $Session.MaxToolCalls; Default = 80 },
        @{ Name = 'MaxParallelTools'; Value = $Session.MaxParallelTools; Default = 4 },
        @{ Name = 'RequestTimeoutSec'; Value = $Session.RequestTimeoutSec; Default = 300 },
        @{ Name = 'ToolTimeoutSec'; Value = $Session.ToolTimeoutSec; Default = 30 }
    )) { if ($null -ne $option.Value -and $option.Value -ne $option.Default) { $command += ' -' + $option.Name + ' ' + $option.Value } }
    Write-Host 'To continue this session from the same directory, run:' -ForegroundColor DarkGray
    Write-FlintColoredText (Protect-FlintText $Session ('  ' + $command)) $Session -Color Blue
    if ($Session.TurnInterrupted) { Write-Host 'Then send /c to continue the interrupted task.' -ForegroundColor DarkGray }
}

function Show-FlintInterruption {
    param([hashtable]$Session)
    Clear-FlintProgress $Session
    Write-Host 'Interrupted.' -ForegroundColor Yellow
}

function Show-FlintDeclined {
    param([hashtable]$Session)
    Clear-FlintProgress $Session
    Write-Host 'Declined. Type what Flint should do instead.' -ForegroundColor Yellow
}

function Show-FlintStopped {
    param([hashtable]$Session)
    Clear-FlintProgress $Session
    Write-Host 'Stopped. Completed steps are kept in the conversation.' -ForegroundColor Yellow
    Write-Host 'Send a new instruction, or /c to continue the task.' -ForegroundColor DarkGray
}
