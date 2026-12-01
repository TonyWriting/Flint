#Requires -Version 5.1
. (Join-Path (Split-Path $PSScriptRoot -Parent) 'TestSupport.ps1')
$script:Writes = @(); $script:TerminalWidth = 100; $script:Answers = @()
function Write-Host {
    param($Object, [switch]$NoNewline, [string]$ForegroundColor)
    $script:Writes += @{ text = [string]$Object; inline = [bool]$NoNewline; color = $ForegroundColor }
}
function Get-FlintTerminalWidth { return $script:TerminalWidth }
function Get-UiText {
    return (@($script:Writes | ForEach-Object { if ($_.inline) { $_.text } else { $_.text + "`n" } }) -join '')
}
function Read-Host {
    if ($script:Answers.Count -eq 0) { throw 'The session list asked for more input than the test gave.' }
    $value = $script:Answers[0]
    $script:Answers = @($script:Answers | Select-Object -Skip 1)
    return $value
}
function Invoke-AgentResponse {
    param($Session, $Payload)
    return New-TestResponse @(@{ type = 'message'; role = 'assistant'; content = @(@{ type = 'output_text'; text = 'Noted.' }) })
}
function New-SavedSession {
    param([string[]]$Questions, [datetime]$LastActive)
    $saved = New-TestSession
    foreach ($question in $Questions) { $null = Invoke-AgentTurn $saved $question }
    Set-ItemProperty -LiteralPath $saved.TrajectoryPath -Name LastWriteTime -Value $LastActive
    return $saved
}
try {
    $directory = Split-Path $Session.TrajectoryPath -Parent
    # The fixture's own session has no question, so there is nothing to resume.
    $script:Writes = @()
    Assert-True ($null -eq (Select-FlintSavedSession $directory $WorkRoot)) 'Start a new session when no session can be resumed.'
    Assert-True ((Get-UiText).Contains('No saved sessions in this working directory.')) 'Say why a new session starts.'

    $now = Get-Date
    $cjk = ConvertFrom-Json '"为什么 contoso-dev 里的 web Pod 一直重启"'
    $recent = New-SavedSession @('Why do the web pods restart?', 'And the probes?', 'Then set `replicas` to 3 | keep <br> as **text**') $now
    $wide = New-SavedSession @(($cjk + ' ') * 8) $now.AddMinutes(-1)
    $pending = New-SavedSession @('Check the HPA settings.') $now.AddMinutes(-2)
    # A question logged after the last checkpoint leaves a turn that cannot be resumed.
    Write-FlintEvent $pending 'user_input' @{ text = 'Unsaved question'; max_model_calls = 30 }
    Set-ItemProperty -LiteralPath $pending.TrajectoryPath -Name LastWriteTime -Value $now.AddMinutes(-2)
    $empty = New-TestSession
    Set-ItemProperty -LiteralPath $empty.TrajectoryPath -Name LastWriteTime -Value $now.AddMinutes(-3)
    $numbered = @(foreach ($number in 1..9) { New-SavedSession @('Question ' + $number) $now.AddMinutes(-10 - $number) })
    $old = New-SavedSession @('An old question') $now.AddDays(-400)

    $script:Writes = @()
    $script:Answers = @('3', '99', 'm', 'm', 'zz', '13')
    $chosen = Select-FlintSavedSession $directory $WorkRoot
    $rendered = Get-UiText
    Assert-True ($chosen.id -ceq $old.Id -and $script:Answers.Count -eq 0) 'Resume the session chosen by its number on a later page.'
    Assert-True ($rendered.Contains('Saved sessions in this working directory, most recent first:')) 'Introduce the list.'
    $lines = @($rendered -split "`n")
    $bar = [string][char]0x2502
    $first = @($lines | Where-Object { $_.Contains('Why do the web pods restart?') })
    Assert-True ($first.Count -eq 1 -and $first[0].Contains($recent.Id.Substring(0, 8)) -and $first[0].Contains($bar + ' today ') -and $first[0].Contains($bar + '    3 ' + $bar)) ('Show the short ID, last activity and number of questions: ' + $first)
    $index = [array]::IndexOf($lines, $first[0])
    Assert-True ($lines[$index + 1].Contains('Last: Then set `replicas` to 3 | keep <br> as **text**')) ('Show the latest question as written, below the first: ' + $lines[$index + 1])
    Assert-True (@($lines | Where-Object { $_.Contains('Question 9') }).Count -eq 1 -and @($lines | Where-Object { $_.Contains('Last: Question') }).Count -eq 0) 'Show one line for a session with one question.'
    # The prompt has no line break here, because Read-Host is replaced; table lines start with a border.
    $table = @($lines | Where-Object { $_.Length -gt 0 -and [int][char]$_[0] -in @(0x2502, 0x250c, 0x251c, 0x2514) })
    $tooWide = @($table | Where-Object { (Get-FlintDisplayWidth $_) -gt 99 } | ForEach-Object { [string](Get-FlintDisplayWidth $_) + ': ' + $_ })
    Assert-True ($tooWide.Count -eq 0) ('Keep every table line within the terminal: ' + ($tooWide -join ' / '))
    Assert-True (@($lines | Where-Object { $_.Contains($cjk) -and $_.Contains([string][char]0x2026) }).Count -eq 1) 'Cut a long question to one line with an ellipsis.'
    Assert-True (-not $rendered.Contains($empty.Id.Substring(0, 8)) -and -not $rendered.Contains($Session.Id.Substring(0, 8))) 'Leave out sessions without a question.'
    Assert-True ($rendered.Contains('The last turn has no saved checkpoint') -and $rendered.Contains('Type a number from 1 to 10.')) 'Explain a choice that cannot be resumed, and keep the list open.'
    Assert-True ($rendered.Contains('An old question') -and $rendered.Contains($bar + ' 13 ' + $bar) -and $rendered.Contains($bar + ' ' + ('{0:D4}-{1:D2}-{2:D2}' -f $now.AddDays(-400).Year, $now.AddDays(-400).Month, $now.AddDays(-400).Day))) 'Number the next page after the first, with the date of older activity.'
    Assert-True ($rendered.Contains('No more sessions.') -and $rendered.Contains('Resume requires a session ID')) 'Answer m past the last page and an invalid ID.'
    Assert-True ($rendered.IndexOf('m for more') -ge 0 -and $rendered.LastIndexOf('m for more') -lt $rendered.IndexOf('An old question')) 'Offer more only while sessions remain.'

    $script:Writes = @(); $script:Answers = @($recent.Id.Substring(0, 8).ToUpperInvariant())
    Assert-True ((Select-FlintSavedSession $directory $WorkRoot).id -ceq $recent.Id) 'Resume by the short ID shown in the list.'
    $script:Writes = @(); $script:Answers = @('')
    Assert-True ($null -eq (Select-FlintSavedSession $directory $WorkRoot) -and (Get-UiText).Contains('Starting a new session.')) 'Start a new session on Enter.'

    $today = (Get-Date).Date
    Assert-True ((Format-FlintSessionTime $today.AddHours(9).AddMinutes(5)) -ceq 'today 09:05' -and (Format-FlintSessionTime $today.AddDays(-1).AddHours(18)) -ceq 'yesterday 18:00') 'Name today and yesterday.'
    $january = $today.AddDays(1 - $today.DayOfYear).AddHours(7)
    if ($january -lt $today.AddDays(-1)) { Assert-True ((Format-FlintSessionTime $january) -ceq '01-01 07:00') 'Give the month and day within this year.' }

    # A row number is read as a number however long the list; other digits can start an ID.
    $many = @(1..1000 | ForEach-Object { @{ id = ('{0:x32}' -f $_) } })
    Assert-True ((Get-FlintSessionChoice '1000' $many) -ceq ('{0:x32}' -f 1000) -and (Get-FlintSessionChoice '1001' $many) -ceq '1001') 'Choose row 1000 by its number.'
    Assert-Throws { Get-FlintSessionChoice '0' $many } '*from 1 to 1000*'
    Assert-True ((Get-FlintSessionChoice '1234' @($many[0])) -ceq '1234') 'Read four or more digits outside the list as an ID.'

    # A trajectory can be edited, so a reason that quotes it reaches the terminal without its controls.
    $escape = [string][char]27
    $forged = [guid]::NewGuid().ToString('N')
    $text = (Get-Content -LiteralPath $numbered[0].TrajectoryPath -Raw -Encoding UTF8).Replace($numbered[0].Id, $forged)
    $text = $text.Replace('"root":' + (ConvertTo-Json $WorkRoot), '"root":' + (ConvertTo-Json ($WorkRoot + $escape + '[2J')))
    Set-Content -LiteralPath (Join-Path $directory ('20250102-000000-' + $forged + '.jsonl')) -Value $text -Encoding UTF8 -NoNewline
    Set-ItemProperty -LiteralPath (Join-Path $directory ('20250102-000000-' + $forged + '.jsonl')) -Name LastWriteTime -Value $now.AddDays(-500)
    $script:Writes = @(); $script:Answers = @($forged.Substring(0, 8), '')
    $null = Select-FlintSavedSession $directory $WorkRoot
    Assert-True ((Get-UiText).Contains('original working directory') -and -not (Get-UiText).Contains($escape)) 'Remove terminal controls from the reason a session cannot be resumed.'

    # Read-FlintSession accepts a unique prefix of a session ID in any letter case.
    Assert-True ((Read-FlintSession $recent.Id.Substring(0, 6).ToUpperInvariant() $directory $WorkRoot).id -ceq $recent.Id) 'Resume by a unique prefix.'
    foreach ($suffix in @('1', '2')) { Set-Content -LiteralPath (Join-Path $directory ('20250101-000000-abcdef' + ('0' * 25) + $suffix + '.jsonl')) -Value '' -Encoding UTF8 }
    Assert-Throws { Read-FlintSession 'abcdef' $directory $WorkRoot } '*matches 2 sessions*'
    Assert-Throws { Read-FlintSession 'abcdee' $directory $WorkRoot } '*was not found*'
    Assert-Throws { Read-FlintSession 'abc' $directory $WorkRoot } '*session ID*'

    # The session ID arrives as a positional value after the -Resume switch.
    $id = $recent.Id
    foreach ($case in @(
        @{ resume = $false; prompt = 'q'; session = ''; id = ''; question = 'q' },
        @{ resume = $true; prompt = ''; session = ''; id = ''; question = '' },
        @{ resume = $true; prompt = $id; session = ''; id = $id; question = '' },
        @{ resume = $true; prompt = 'q'; session = $id; id = $id; question = 'q' },
        @{ resume = $true; prompt = $id; session = 'q'; id = $id; question = 'q' },
        @{ resume = $true; prompt = 'q'; session = ''; id = ''; question = 'q' }
    )) {
        $start = Resolve-FlintResumeArguments -Resume:$case.resume -Prompt $case.prompt -SessionId $case.session
        Assert-True ($start.Id -ceq $case.id -and $start.Prompt -ceq $case.question) ('Separate the session ID from the question: ' + (ConvertTo-Json $case -Compress))
    }
    Assert-Throws { Resolve-FlintResumeArguments -Prompt 'first' -SessionId 'second' } '*Unexpected argument*'
    Assert-Throws { Resolve-FlintResumeArguments -Resume -Prompt $id -SessionId $id } '*one session ID*'

    # New-AgentSession resumes the session chosen from the list.
    $script:Answers = @('2')
    Push-Location -LiteralPath $WorkRoot
    try { $resumed = New-AgentSession -ConfigFile (Join-Path $TestRoot 'flint.ini') -ChooseSession } finally { Pop-Location }
    Assert-True ($resumed.Id -ceq $wide.Id -and $resumed.ResumedFrom -and @($resumed.History | Where-Object { $_.role -eq 'user' }).Count -eq 1) 'Resume the chosen session with its conversation.'
    Write-Host 'All session list tests passed.'
} finally { Remove-TestFixture }
