#Requires -Version 5.1
. (Join-Path (Split-Path $PSScriptRoot -Parent) 'TestSupport.ps1')
$script:Writes = @(); $script:TerminalWidth = 100
function Write-Host {
    param($Object, [switch]$NoNewline, [string]$ForegroundColor)
    $script:Writes += @{ text = [string]$Object; inline = [bool]$NoNewline; color = $ForegroundColor }
}
function Get-FlintTerminalWidth { return $script:TerminalWidth }
function Get-UiText {
    return (@($script:Writes | ForEach-Object { if ($_.inline) { $_.text } else { $_.text + "`n" } }) -join '')
}
function Read-Host { return 'A question' }
try {
    Show-FlintSession $Session
    $startup = Get-UiText
    Assert-True ($startup.Contains($Session.Model) -and $startup.Contains('/help')) 'Show the model and a short command hint.'
    foreach ($noise in @('Trajectory:', 'tokens:', 'unknown', '-ContextWindow', 'calls:')) {
        Assert-True (-not $startup.Contains($noise)) 'Keep diagnostics out of the default header.'
    }
    $script:Writes = @()
    Show-FlintSession $Session -Details
    Assert-True ((Get-UiText).Contains($Session.TrajectoryPath) -and (Get-UiText).Contains('Model calls:')) 'Expose diagnostics only when explicitly requested.'
    $script:Writes = @()
    $prompt = Read-FlintPrompt $Session
    Assert-True ($prompt -ceq 'A question' -and (Get-UiText).Trim() -ceq '>') 'Read input with only the native prompt.'
    $Session.ContextWindow = 1000; $Session.LastInputTokens = 100
    $script:Writes = @()
    $null = Read-FlintPrompt $Session
    Assert-True ((Get-UiText).Trim() -ceq '>') 'Keep usage details out of the input area.'
    $script:Writes = @()
    Show-FlintHelp
    Assert-True ((Get-UiText).Contains('Ctrl+C') -and -not (Get-UiText).Contains('Esc') -and -not (Get-UiText).Contains('Shift+Enter')) 'Advertise only supported input shortcuts.'

    # Blank entries: the console echoes Enter as a newline, so ANSI moves back up and redraws the prompt.
    $script:Inputs = @('', '   ', 'Next question')
    function Read-Host {
        $value = $script:Inputs[0]
        $script:Inputs = @($script:Inputs | Select-Object -Skip 1)
        return $value
    }
    $escape = [string][char]27
    $Session.Ui.Live = $true; $Session.Ui.Ansi = $true
    $script:Writes = @()
    $prompt = Read-FlintPrompt $Session
    $redraws = @($script:Writes | Where-Object { $_.text -ceq ($escape + '[1A' + $escape + '[2K' + "`r") }).Count
    $lines = @($script:Writes | Where-Object { -not $_.inline }).Count
    Assert-True ($prompt -ceq 'Next question' -and $redraws -eq 2 -and $lines -eq 1) 'Keep the prompt on the same line after blank entries.'
    $script:Inputs = @('', 'Again')
    $Session.Ui.Ansi = $false
    $script:Writes = @()
    $prompt = Read-FlintPrompt $Session
    $prompts = @($script:Writes | Where-Object { $_.text -ceq '> ' }).Count
    Assert-True ($prompt -ceq 'Again' -and $prompts -eq 2 -and @($script:Writes | Where-Object { -not $_.inline }).Count -eq 1 -and -not (Get-UiText).Contains($escape)) 'Without ANSI, reprint the prompt without a spacer line.'
    $script:Inputs = @('')
    $Session.Ui.Live = $false
    Assert-True ((Read-FlintPrompt $Session) -ceq '') 'Return blank redirected input to the caller.'

    # Read-Host returns one line at a time; the rest of a paste is already waiting in the console.
    function Test-FlintPendingInput { return $script:Inputs.Count -gt 0 }
    $Session.Ui.Live = $true
    $script:Inputs = @('Error from pod api:', 'status CrashLoopBackOff', '', 'what is wrong?', '')
    Assert-True ((Read-FlintPrompt $Session) -ceq "Error from pod api:`nstatus CrashLoopBackOff`n`nwhat is wrong?") 'Send a multi-line paste as one message, keeping inner blank lines.'
    function Test-FlintPendingInput { return $false }
    $script:Inputs = @('Typed question', 'Next question')
    Assert-True ((Read-FlintPrompt $Session) -ceq 'Typed question' -and $script:Inputs.Count -eq 1) 'Send a typed line on Enter without waiting for more input.'
    function Test-FlintPendingInput { return $true }
    $script:Inputs = @('First command', 'Second command')
    $Session.Ui.Live = $false
    Assert-True ((Read-FlintPrompt $Session) -ceq 'First command' -and $script:Inputs.Count -eq 1) 'Keep one message per line for redirected input.'
    function Test-FlintPendingInput { return $false }

    $Session.Ui.Live = $true; $Session.Ui.Ansi = $false
    Start-FlintTurnUi $Session
    $Session.Ui.Started = [datetime]::UtcNow.AddSeconds(-18.1)
    $script:Writes = @()
    Show-FlintActivity $Session 'Thinking'
    $count = $script:Writes.Count
    Update-FlintProgress $Session
    Assert-True ($script:Writes.Count -eq $count) 'Do not repaint the same elapsed second.'
    $Session.Ui.Started = [datetime]::UtcNow.AddSeconds(-19.1)
    Update-FlintProgress $Session
    Assert-True ((Get-UiText).Contains('Working (18s') -and (Get-UiText).Contains('Working (19s')) 'Advance elapsed seconds in place.'
    Assert-True (@($script:Writes | Where-Object { -not $_.inline }).Count -eq 0) 'Never scroll the transcript for timer updates.'
    Assert-True (@($script:Writes | Where-Object { $_.text.StartsWith("`r") }).Count -gt 0) 'Erase the previous frame before drawing the next one.'
    $script:TerminalWidth = 30
    Show-FlintActivity $Session 'Running kubectl'
    Assert-True ($Session.Ui.Width -lt 30) 'Keep a progress frame within the terminal width.'
    Stop-FlintTurnUi $Session
    Assert-True ($Session.Ui.Width -eq 0 -and -not $Session.Ui.Active) 'Remove the timer at completion.'

    $script:Writes = @()
    Show-FlintToolResult $Session 'write_file' @{ path = 'report.md' } @{ status = 'ok'; exit_code = 0; duration_ms = 942; output = 'Repeated raw output' }
    Assert-True ((Get-UiText).Contains('Wrote report.md') -and -not (Get-UiText).Contains('942') -and -not (Get-UiText).Contains('Repeated raw output')) 'Summarize successful tools without duplicate data or timing noise.'
    $script:Writes = @()
    Show-FlintToolResult $Session 'read_file' @{ path = 'note.txt' } @{ status = 'error'; exit_code = 7; output = 'Access denied test-api-key' }
    Assert-True ((Get-UiText).Contains('exit 7') -and (Get-UiText).Contains('Access denied') -and -not (Get-UiText).Contains('test-api-key')) 'Keep failures actionable and redact credentials.'
    $script:Writes = @()
    Show-FlintToolResult $Session 'run_command' @{ executor = 'kubectl'; arguments = @('get', 'pods', '--context', 'cc-test', '--selector', 'app in (web, api)') } @{ status = 'ok'; exit_code = 0; output = 'pod list' }
    Assert-True ((Get-UiText).Contains("Ran kubectl get pods --context cc-test --selector 'app in (web, api)'") -and -not (Get-UiText).Contains('pod list')) 'Show the command kubectl ran, quoting arguments with spaces.'
    $script:Writes = @()
    Show-FlintToolResult $Session 'run_command' @{ executor = 'kubectl'; arguments = @('patch', 'deployments', 'web', '--patch', ('x' * 400)) } @{ status = 'error'; exit_code = 1; output = 'conflict' }
    $failure = Get-UiText
    Assert-True ($failure.Contains('! kubectl patch deployments web --patch xxx') -and $failure.Contains('...: error (exit 1)') -and $failure.Length -lt 300) ('Name a failed command, cut short when it is long: ' + $failure)
    $script:Writes = @()
    Show-FlintToolResult $Session 'run_command' @{ executor = 'kubectl'; arguments = @('get', 'pods', '--token', 'test-api-key') } @{ status = 'error'; exit_code = $null; output = 'Tool arguments contain one of Flint''s own credentials.' }
    Assert-True ((Get-UiText).Contains('! kubectl get pods --token [redacted]: error') -and -not (Get-UiText).Contains('test-api-key')) ('Redact credentials in a displayed command: ' + (Get-UiText))
    # The cut at 200 characters falls inside the key, which must already be redacted by then.
    $script:Writes = @()
    Show-FlintToolResult $Session 'run_command' @{ executor = 'kubectl'; arguments = @('get', ('a' * 177), 'test-api-key') } @{ status = 'error'; exit_code = $null; output = 'Rejected.' }
    Assert-True (-not (Get-UiText).Contains('test-ap')) ('Redact a credential before cutting the command short: ' + (Get-UiText))
    $script:Writes = @()
    Show-FlintToolResult $Session 'run_command' @{ executor = 'kubectl'; arguments = @('patch', 'widgets', 'a', '--patch', '{"pass\u0077ord":"hunter2"}') } @{ status = 'ok'; exit_code = 0; output = 'patched' }
    Assert-True (-not (Get-UiText).Contains('hunter2')) ('Redact credential fields inside JSON arguments by their structure: ' + (Get-UiText))
    $script:Writes = @()
    Show-FlintToolResult $Session 'run_command' @{ executor = 'kubectl'; arguments = @('patch', 'widgets', 'a', '--patch={"pass\u0077ord":"hunter2"}') } @{ status = 'ok'; exit_code = 0; output = 'patched' }
    Assert-True (-not (Get-UiText).Contains('hunter2')) ('Redact credential fields in JSON written as an option value: ' + (Get-UiText))

    # Paths inside the working directory are shown relative to it; the arguments keep the path as given.
    $script:Writes = @()
    $resultPath = Join-Path $Session.Root '.flint\results\0123\4567.json'
    Show-FlintToolResult $Session 'read_file' @{ path = $resultPath.ToUpperInvariant(); json_path = 'status' } @{ status = 'ok'; exit_code = 0; output = '{}' }
    Show-FlintToolResult $Session 'run_command' @{ executor = 'kubectl'; arguments = @('get', 'pods') } @{ status = 'ok'; exit_code = 0; output = '{}'; result_path = $resultPath }
    Show-FlintToolResult $Session 'list_files' @{ path = $Session.Root } @{ status = 'ok'; exit_code = 0; output = '{}' }
    Show-FlintToolResult $Session 'read_file' @{ path = 'C:\Elsewhere\note.txt' } @{ status = 'ok'; exit_code = 0; output = 'x' }
    $shown = Get-UiText
    Assert-True ($shown.Contains('Read .FLINT\RESULTS\0123\4567.JSON at status') -and $shown.Contains('Saved response: .flint\results\0123\4567.json') -and
        $shown.Contains('Listed files in .') -and $shown.Contains('Read C:\Elsewhere\note.txt') -and -not $shown.Contains($Session.Root)) ('Show paths inside the working directory relative to it: ' + $shown)
    Assert-True ((Get-FlintDisplayPath 'C:\Work\Flint' 'c:/work/flint/.flint/a.json') -ceq '.flint\a.json' -and (Get-FlintDisplayPath 'C:\Work\Flint' 'C:\Work\Flint2\a.json') -ceq 'C:\Work\Flint2\a.json' -and
        (Get-FlintDisplayPath 'C:\Work\Flint' 'note.txt') -ceq 'note.txt') 'Match the working directory by whole names, and keep relative paths as given.'

    # The approval prompt lists JSON arguments below the command, as written: quotes and escapes stay as kubectl receives them.
    $patch = '[{"op":"test","path":"/metadata/resourceVersion","value":"42"},{"op":"add","path":"/spec/template/metadata/annotations/note","value":"a \u0026 \"b\""}]'
    $lines = @(Get-FlintApprovalCommandLines 'kubectl' @('patch', 'widgets', 'a', '--context', 'cluster', '--type=json', '--patch', $patch))
    $expected = @(
        'Command: kubectl patch widgets a --context cluster --type=json --patch <JSON below>',
        '--patch:',
        '  [',
        '    {"op":"test","path":"/metadata/resourceVersion","value":"42"},',
        '    {"op":"add","path":"/spec/template/metadata/annotations/note","value":"a \u0026 \"b\""}',
        '  ]'
    )
    Assert-True (($lines -join "`n") -ceq ($expected -join "`n")) ('List each element of a JSON argument on its own line: ' + ($lines -join "`n"))
    # A container breaks into one member per line only while it holds containers and does not fit in 100 characters.
    $merge = '{"spec":{"template":{"metadata":{"annotations":{"example.com/restart":"2026-11-30"}}}}, "replicas": 2}'
    $lines = @(Get-FlintApprovalCommandLines 'kubectl' @('patch', 'widgets', 'a', ('--patch=' + $merge)))
    $expected = @(
        'Command: kubectl patch widgets a --patch=<JSON below>',
        '--patch:',
        '  {',
        '    "spec":{"template":{"metadata":{"annotations":{"example.com/restart":"2026-11-30"}}}},',
        '    "replicas": 2',
        '  }'
    )
    Assert-True (($lines -join "`n") -ceq ($expected -join "`n")) ('Lay out JSON written as an option value: ' + ($lines -join "`n"))
    $lines = @(Get-FlintApprovalCommandLines 'kubectl' @('patch', 'widgets', 'a', '-p', ('{"spec":{"template":{"spec":{"containers":[{"name":"web","image":"contoso.azurecr.io/web:1.2.3","args":["--verbose"]}]}}}}')))
    $expected = @(
        'Command: kubectl patch widgets a -p <JSON below>',
        '-p:',
        '  {',
        '    "spec":{',
        '      "template":{',
        '        "spec":{',
        '          "containers":[{"name":"web","image":"contoso.azurecr.io/web:1.2.3","args":["--verbose"]}]',
        '        }',
        '      }',
        '    }',
        '  }'
    )
    Assert-True (($lines -join "`n") -ceq ($expected -join "`n")) ('Break nested JSON until it fits: ' + ($lines -join "`n"))
    # Arguments that only look like JSON stay in the command line.
    $lines = @(Get-FlintApprovalCommandLines 'kubectl' @('get', 'pods', '-o', 'jsonpath={.items[*].metadata.name}', '--template={{.metadata.name}}', '{.status}', '["open"', '--selector', 'app in (web, api)', '[]'))
    Assert-True (($lines -join "`n") -ceq ("Command: kubectl get pods -o 'jsonpath={.items[*].metadata.name}' '--template={{.metadata.name}}' '{.status}' '[`"open`"' --selector 'app in (web, api)' <JSON below>`nArgument 10:`n  []")) ('Keep text that is not JSON in the command line: ' + ($lines -join "`n"))
    foreach ($text in @('{"note":"\q"}', '["\u12XZ"]', '{"a":"\u00e9\n\/"}')) {
        $expectedJson = $text -ceq '{"a":"\u00e9\n\/"}'
        Assert-True ((@(Get-FlintJsonLines $text).Count -gt 0) -eq $expectedJson) ('Treat only JSON escapes as JSON: ' + $text)
    }
    # An argument PowerShell would interpret is quoted, so distinct arguments never display alike.
    $q = [string][char]39
    foreach ($case in @(
        @{ text = 'note=$HOME'; shown = $q + 'note=$HOME' + $q },
        @{ text = ''; shown = $q + $q },
        @{ text = $q + $q; shown = $q * 6 },
        @{ text = 'a`b'; shown = $q + 'a`b' + $q },
        @{ text = 'say"hi"'; shown = $q + 'say"hi"' + $q },
        @{ text = 'it' + [char]0x2019 + 's'; shown = $q + 'it' + [char]0x2019 + [char]0x2019 + 's' + $q },
        @{ text = '@team'; shown = $q + '@team' + $q },
        @{ text = 'a;b|c&d'; shown = $q + 'a;b|c&d' + $q },
        @{ text = 'x#1'; shown = 'x#1' },
        @{ text = '--context=cc-test'; shown = '--context=cc-test' }
    )) { Assert-True ((Format-FlintCommandArgument $case.text) -ceq $case.shown) ('Quote an argument PowerShell would interpret: ' + $case.text + ' shown as ' + (Format-FlintCommandArgument $case.text)) }

    $script:Writes = @()
    $markdown = @'
## Summary
**Files**
- `notes.txt`
```powershell
Write-Host "**keep** `literal`"
```
    **indented code**
> A quote
'@
    Write-FlintMarkdown $markdown $Session
    $rendered = Get-UiText
    Assert-True ($rendered.Contains('Summary') -and -not $rendered.Contains('## Summary') -and -not $rendered.Contains('**Files**') -and -not $rendered.Contains('`notes.txt`')) 'Render headings, emphasis and inline code.'
    Assert-True ($rendered.Contains('Write-Host "**keep** `literal`"') -and $rendered.Contains('    **indented code**')) 'Preserve fenced and indented code literally.'
    Assert-True (-not $rendered.Contains('```')) 'Hide code fences in the presentation.'
    Assert-True (@($script:Writes | Where-Object { $_.text -eq 'notes.txt' -and $_.color -eq 'Blue' }).Count -eq 1) 'Keep reply code distinct from user input.'
    $script:Writes = @()
    Write-FlintMarkdown ('safe' + [char]27 + '[2Jtest-api-key') $Session
    Assert-True (-not (Get-UiText).Contains([string][char]27) -and -not (Get-UiText).Contains('test-api-key')) 'Do not interpret terminal controls supplied by the model.'

    $script:Writes = @(); $script:TerminalWidth = 100
    Write-FlintMarkdown '[**OpenAI**](https://www.openai.com "Visit") and [topic](https://example.com/a_(b)) and <https://example.org> and `[[raw]](url)`' $Session
    $rendered = Get-UiText
    Assert-True ($rendered.Contains('OpenAI (https://www.openai.com)') -and $rendered.Contains('topic (https://example.com/a_(b))')) 'Render link labels and complete URLs, including titles and balanced parentheses.'
    Assert-True (-not $rendered.Contains('[**OpenAI**]') -and -not $rendered.Contains('<https://example.org>') -and $rendered.Contains('[[raw]](url)')) 'Remove link markup outside code and keep inline code literal.'
    Assert-True (-not $rendered.Contains([string][char]27)) 'Keep plain link fallback free of terminal controls.'
    $script:Writes = @()
    Write-FlintMarkdown '[sample.md](sample.md) [`sample.md`](sample.md) [**sample.md**](sample.md) [sample\.md](sample.md) [sample.md](notes/sample.md)' $Session
    Assert-True ((Get-UiText).Trim() -ceq 'sample.md sample.md sample.md sample.md sample.md (notes/sample.md)') 'Compare the rendered label to the target, keeping distinct paths visible.'
    $Session.Ui.Ansi = $true
    $script:Writes = @()
    Write-FlintMarkdown ('[OpenAI](https://www.openai.com) [bad](javascript:alert) [local](README.md) ' + [char]27 + ']8;;https://injected.example' + [char]7 + 'text' + [char]27 + ']8;;' + [char]7) $Session
    $rendered = Get-UiText
    Assert-True ($rendered.Contains(([string][char]27 + ']8;;https://www.openai.com' + [char]27 + '\'))) 'Make validated web link labels clickable in live VT terminals.'
    Assert-True (-not $rendered.Contains(']8;;javascript:') -and -not $rendered.Contains(']8;;README.md') -and -not $rendered.Contains('injected.example')) 'Never promote unsafe targets or model-supplied controls to terminal links.'
    $Session.Ui.Live = $false; $script:Writes = @()
    Write-FlintMarkdown '[OpenAI](https://www.openai.com)' $Session
    Assert-True (-not (Get-UiText).Contains([string][char]27)) 'Never emit hyperlink escapes when output is redirected.'
    $Session.Ui.Ansi = $false

    $cn = ConvertFrom-Json '{"name":"\u540d\u79f0","state":"\u72b6\u6001","notes":"\u8bf4\u660e","service":"\u670d\u52a1","ok":"\u2705\u6b63\u5e38","warn":"\u26a0\ufe0f\u8b66\u544a","bad":"\u274c\u5f02\u5e38","running":"\u6b63\u5728\u8fd0\u884c","check":"\u9700\u8981\u68c0\u67e5","stopped":"\u5df2\u505c\u6b62"}'
    $table = @(
        "| $($cn.name) | $($cn.state) | $($cn.notes) |", '|---|:---:|---|',
        "| $($cn.service) A | $($cn.ok) | $($cn.running) |", "| $($cn.service) B | $($cn.warn) | $($cn.check) |", "| $($cn.service) C | $($cn.bad) | $($cn.stopped) |"
    ) -join "`n"
    $script:Writes = @(); Write-FlintMarkdown $table $Session
    $rendered = Get-UiText; $bar = [string][char]0x2502
    $expected = $bar + ' ' + $cn.service + ' A ' + $bar + ' ' + $cn.warn + ' ' + $bar + ' ' + $cn.check + ' ' + $bar
    Assert-True ($rendered.Contains($expected.Replace(' A ', ' B '))) 'Align Chinese and variation-selector emoji by terminal cells, not UTF-16 length.'
    Assert-True (-not $rendered.Contains('|---|') -and $rendered.Contains([string][char]0x250c)) 'Replace Markdown table delimiters with a formatted table.'
    foreach ($row in ($rendered.TrimEnd("`n") -split "`n")) { Assert-True ((Get-FlintDisplayWidth $row) -eq 30) 'Keep every table border and row at the same display width.' }
    foreach ($sample in @(
        @{ text = 'abc 123'; width = 7 }, @{ text = $cn.name; width = 4 }, @{ text = $cn.warn; width = 6 },
        @{ text = (ConvertFrom-Json '"e\u0301"'); width = 1 }, @{ text = (ConvertFrom-Json '"\ud83d\udc69\u200d\ud83d\udcbb"'); width = 2 },
        @{ text = (ConvertFrom-Json '"\ud83d\udc4d\ud83c\udffd"'); width = 2 }, @{ text = (ConvertFrom-Json '"1\ufe0f\u20e3"'); width = 2 },
        @{ text = (ConvertFrom-Json '"\ud83c\udde8\ud83c\uddf3"'); width = 2 }
    )) { Assert-True ((Get-FlintDisplayWidth $sample.text) -eq $sample.width) 'Measure common text and emoji without splitting a displayed character.' }

    $script:Writes = @()
    Write-FlintMarkdown @'
Name | Value | Count
:--- | :---: | ---:
**One** | `a|b` | 123
Two | a\|b | 7
Short | value
Extra | value | 8 | retained

Not | a table
still ordinary text
```markdown
[link](https://example.com)
| Raw | Table |
|---|---|
```
    [literal](https://example.com)
'@ $Session
    $rendered = Get-UiText
    Assert-True ($rendered.Contains('a|b') -and -not $rendered.Contains('**One**') -and -not $rendered.Contains('`a|b`')) 'Parse pipes in code and escaped pipes without creating extra columns.'
    Assert-True ($rendered.Contains('   7') -and $rendered.Contains('8 | retained') -and $rendered.Contains('Short')) 'Apply alignment and preserve short and extra table cells.'
    Assert-True ($rendered.Contains('Not | a table') -and $rendered.Contains('| Raw | Table |') -and $rendered.Contains('[link](https://example.com)') -and $rendered.Contains('    [literal](https://example.com)')) 'Require a delimiter row and preserve code block examples literally.'

    # GitHub Markdown breaks a line inside a table cell with <br>. Each break starts a line of the cell, the widest line
    # sets the column width, and code keeps the tag as written.
    $script:Writes = @()
    Write-FlintMarkdown @'
| Profile | Weight |
|---|---:|
| **east**<br>`east.example.net` | 50 |
| north<BR/>`a<br>b`<br /> | 5 |

Before<br>after and `code<br>kept`
'@ $Session
    $h = [string][char]0x2500; $v = [string][char]0x2502
    $expected = @(
        ([string][char]0x250c + $h * 18 + [char]0x252c + $h * 8 + [char]0x2510),
        ($v + ' Profile' + ' ' * 10 + $v + ' Weight ' + $v),
        ([string][char]0x251c + $h * 18 + [char]0x253c + $h * 8 + [char]0x2524),
        ($v + ' east' + ' ' * 13 + $v + '     50 ' + $v),
        ($v + ' east.example.net ' + $v + ' ' * 8 + $v),
        ($v + ' north' + ' ' * 12 + $v + '      5 ' + $v),
        ($v + ' a<br>b' + ' ' * 11 + $v + ' ' * 8 + $v),
        ($v + ' ' * 18 + $v + ' ' * 8 + $v),
        ([string][char]0x2514 + $h * 18 + [char]0x2534 + $h * 8 + [char]0x2518),
        '', 'Before', 'after and code<br>kept'
    ) -join "`n"
    $rendered = (Get-UiText).TrimEnd("`n")
    Assert-True ($rendered -ceq $expected) ("Render <br> in a table cell and in text as a line break, and keep it in code. Got:`n" + $rendered)

    foreach ($terminalWidth in @(24, 12)) {
        $script:TerminalWidth = $terminalWidth; $script:Writes = @()
        Write-FlintMarkdown $table $Session
        $rendered = Get-UiText
        foreach ($row in ($rendered -split "`n")) { Assert-True ((Get-FlintDisplayWidth $row) -lt $terminalWidth) 'Wrap or stack tables within a narrow terminal.' }
        Assert-True ($rendered.Contains($cn.service) -and $rendered.Contains($cn.check.Substring(0, 2))) 'Retain table content in narrow layouts.'
    }
    $script:TerminalWidth = 100
    $Session.History = @(
        @{ role = 'user'; content = 'Please keep **literal** test-api-key.' },
        @{ type = 'reasoning'; encrypted_content = 'opaque-private-reasoning'; summary = @() },
        @{ type = 'function_call'; name = 'write_file'; call_id = 'past_write'; arguments = '{"path":"report.md","content":"Hidden raw write body"}' },
        @{ type = 'function_call_output'; call_id = 'past_write'; output = '{"status":"ok","exit_code":0,"output":"Hidden raw tool output"}' },
        @{ type = 'message'; role = 'assistant'; content = @(@{ type = 'output_text'; text = "## Prior answer`n**Done**. [docs](https://example.com)" }) },
        @{ role = 'user'; content = @(@{ type = 'input_text'; text = 'And then?' }) },
        @{ type = 'message'; role = 'assistant'; content = @(@{ type = 'refusal'; refusal = 'Saved refusal.' }) }
    )
    $historyBefore = ConvertTo-Json -InputObject $Session.History -Depth 32 -Compress
    $sequenceBefore = $Session.EventSequence; $callsBefore = $Session.ModelCalls
    function Invoke-AgentResponse { throw 'History rendering must not call the model.' }
    function Invoke-AgentTool { throw 'History rendering must not execute tools.' }
    $script:Writes = @(); Show-FlintHistory $Session
    $rendered = Get-UiText
    Assert-True ($rendered.Contains('> Please keep **literal** [redacted].') -and $rendered.Contains('> And then?')) 'Restore user messages literally, with credentials redacted.'
    Assert-True ($rendered.Contains('Prior answer') -and $rendered.Contains('Done. docs (https://example.com)') -and $rendered.Contains('Saved refusal.') -and -not $rendered.Contains('## Prior answer')) 'Render saved assistant replies with the normal Markdown renderer.'
    Assert-True ($rendered.IndexOf('> Please') -lt $rendered.IndexOf('Wrote report.md') -and $rendered.IndexOf('Wrote report.md') -lt $rendered.IndexOf('Prior answer')) 'Display messages and tool results in conversation order.'
    foreach ($hidden in @('test-api-key', 'opaque-private-reasoning', 'Hidden raw write body', 'Hidden raw tool output')) {
        Assert-True (-not $rendered.Contains($hidden)) 'Keep credentials, reasoning and raw tool internals out of the restored transcript.'
    }
    Assert-True ((ConvertTo-Json -InputObject $Session.History -Depth 32 -Compress) -ceq $historyBefore -and $Session.EventSequence -eq $sequenceBefore -and $Session.ModelCalls -eq $callsBefore) 'History display must not change conversation state, usage or the trajectory.'
    $Session.History = @(); $script:Writes = @(); Show-FlintHistory $Session
    Assert-True ($script:Writes.Count -eq 0) 'Show nothing for an empty conversation.'
    $Session.ModelCalls = 0; $Session.UsageReports = 0; $Session.InputTokens = 0L; $Session.OutputTokens = 0L
    $Session.CachedReported = $false; $Session.ReasoningReported = $false
    $script:Writes = @(); Show-FlintExit $Session
    Assert-True ((Get-UiText).Contains('Token usage: total=0 input=0 output=0') -and (Get-UiText).Contains('-Resume ' + $Session.Id)) 'Report measured zero usage and a resume command when no model call was made.'
    $Session.ModelCalls = 3; $Session.UsageReports = 2
    $Session.InputTokens = 1234L; $Session.OutputTokens = 56L; $Session.CachedTokens = 1000L; $Session.ReasoningTokens = 20L
    $Session.CachedReported = $true; $Session.ReasoningReported = $true
    $script:Writes = @(); Show-FlintExit $Session
    $rendered = Get-UiText
    Assert-True ($rendered.Contains('total=1,290 input=1,234 (cached=1,000) output=56 (reasoning=20)')) 'Count cached input and reasoning output once in the exit total.'
    Assert-True ($rendered.Contains('1 request(s) without reported usage') -and $rendered.Contains("& '" + $Session.EntryPath + "' -Resume " + $Session.Id)) 'Show partial usage honestly and print a runnable resume command.'
    $Session.UsageReports = 0
    $script:Writes = @(); Show-FlintExit $Session
    Assert-True ((Get-UiText).Contains('Token usage: not reported') -and -not (Get-UiText).Contains('total=')) 'Never present missing API usage as measured zero tokens.'
    $Session.LogFailed = $true
    $script:Writes = @(); Show-FlintExit $Session
    Assert-True (-not (Get-UiText).Contains('-Resume') -and (Get-UiText).Contains('could not be saved')) 'Do not promise a resumable session after a persistence failure.'
} finally { Remove-TestFixture }
Microsoft.PowerShell.Utility\Write-Host 'All UI tests passed.'
