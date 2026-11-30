#Requires -Version 5.1
. (Join-Path (Split-Path $PSScriptRoot -Parent) 'TestSupport.ps1')
function Invoke-AgentResponse {
    param($Session, $Payload)
    $script:ResumedPayload = $Payload
    return @{ status = 'completed'; output = @(@{ type = 'message'; role = 'assistant'; content = @(@{ type = 'output_text'; text = 'Continued.' }) });
        usage = @{ input_tokens = 9; output_tokens = 4; input_tokens_details = @{ cached_tokens = 3 }; output_tokens_details = @{ reasoning_tokens = 2 } } }
}
try {
    $Session.History = @(
        @{ role = 'user'; content = 'Remember this test-api-key.' },
        @{ type = 'reasoning'; encrypted_content = 'opaque-reasoning'; summary = @() },
        @{ type = 'function_call'; name = 'write_file'; call_id = 'uncertain_write'; arguments = '{"path":"report.md","content":"draft"}' },
        @{ type = 'function_call_output'; call_id = 'uncertain_write'; output = '{"status":"interrupted","output":"Verify the actual state before repeating any write."}' }
    )
    $Session.ModelCalls = 3; $Session.UsageReports = 2
    $Session.InputTokens = 1234L; $Session.OutputTokens = 56L; $Session.CachedTokens = 1000L; $Session.ReasoningTokens = 20L
    $Session.CachedReported = $true; $Session.ReasoningReported = $true
    $Session.LastInputTokens = 100; $Session.LastOutputTokens = 20; $Session.EstimatedTokens = 180
    Write-FlintCheckpoint $Session
    $source = Get-Content -LiteralPath $Session.TrajectoryPath -Raw -Encoding UTF8
    Assert-True (-not $source.Contains('test-api-key')) 'Redact credentials from the saved conversation.'
    $directory = Split-Path $Session.TrajectoryPath -Parent
    $previousSequence = $Session.EventSequence
    $resumed = New-TestSession -Resume $Session.Id
    Assert-True ($resumed.Id -ceq $Session.Id -and $resumed.TrajectoryPath -ceq $Session.TrajectoryPath) 'Keep the original session ID and trajectory path on resume.'
    Assert-True ($resumed.EventSequence -eq ($previousSequence + 2)) 'Append the resume event and checkpoint after the existing event sequence.'
    Assert-True ([string]$resumed.Started.Kind -eq 'Utc' -and ($resumed.Started - $Session.Started).TotalMilliseconds -gt -10 -and ($resumed.Started - $Session.Started).TotalMilliseconds -lt 10) 'Restore the original UTC time origin independently of the local timezone.'
    Assert-True ($resumed.History.Count -eq 4 -and $resumed.History[0].content -eq 'Remember this [redacted].') 'Restore a flat conversation with redacted input.'
    Assert-True ($resumed.History[1].encrypted_content -eq 'opaque-reasoning') 'Preserve opaque reasoning for stateless continuation.'
    Assert-True ((ConvertFrom-Json $resumed.History[3].output).status -eq 'interrupted') 'Preserve uncertain tool outcomes without replaying the tool.'
    Assert-True ($resumed.InputTokens -eq 1234 -and $resumed.CachedTokens -eq 1000 -and $resumed.ReasoningTokens -eq 20 -and $resumed.UsageReports -eq 2) 'Restore cumulative reported usage and unreported requests.'
    $answer = Invoke-AgentTurn $resumed 'Continue with a read before any write.'
    Assert-True ($answer -eq 'Continued.' -and $script:ResumedPayload.input.Count -eq 5) 'Send restored history and the new user message in the next model request.'
    Assert-True ($resumed.InputTokens -eq 1243 -and $resumed.OutputTokens -eq 60 -and $resumed.CachedTokens -eq 1003 -and $resumed.ReasoningTokens -eq 22) 'Accumulate new usage on the restored totals without double counting.'
    Assert-True ((Get-Content -LiteralPath $Session.TrajectoryPath -Raw -Encoding UTF8).StartsWith($source)) 'Preserve every existing record and append new events.'
    $again = New-TestSession -Resume $Session.Id.ToUpperInvariant()
    Assert-True ($again.Id -ceq $Session.Id -and $again.History.Count -eq $resumed.History.Count -and $again.InputTokens -eq 1243) 'Keep identity, history and usage stable across repeated resumes.'
    Assert-True ($again.Started -eq $resumed.Started) 'Keep the session time origin across resumes.'
    $resumed = $again
    $events = @(Get-TestEvents $resumed.TrajectoryPath)
    Assert-True (@($events | Where-Object { $_.event -eq 'session_started' }).Count -eq 1 -and @($events | Where-Object { $_.event -eq 'session_resumed' }).Count -eq 2) 'Distinguish session creation from continuation.'
    # Each start and resume records the Flint commit it ran on, read from the files git keeps.
    $commit = Get-FlintInstallCommit $RepoRoot
    if (Test-Path -LiteralPath (Join-Path $RepoRoot '.git\HEAD') -PathType Leaf) { Assert-True ($commit -cmatch '^[0-9a-f]{40}$') ('Find the commit of a git clone: ' + $commit) }
    Assert-True (@($events | Where-Object { $_.event -in @('session_started', 'session_resumed') -and $_.data.flint_commit -cne $commit }).Count -eq 0) 'Record the Flint commit at every start and resume.'
    $clone = Join-Path $TestRoot 'clone'
    New-Item -ItemType Directory -Path (Join-Path $clone '.git\refs\heads\feature') -Force | Out-Null
    $head = Join-Path $clone '.git\HEAD'
    Set-Content -LiteralPath $head -Value 'ref: refs/heads/feature/x' -Encoding ASCII
    Set-Content -LiteralPath (Join-Path $clone '.git\refs\heads\feature\x') -Value ('a' * 40) -Encoding ASCII
    Assert-True ((Get-FlintInstallCommit $clone) -ceq ('a' * 40)) 'Follow HEAD to the commit of its branch.'
    Remove-Item -LiteralPath (Join-Path $clone '.git\refs\heads\feature\x')
    Set-Content -LiteralPath (Join-Path $clone '.git\packed-refs') -Value @('# pack-refs with: peeled fully-peeled sorted', (('b' * 40) + ' refs/heads/feature/x'), (('c' * 40) + ' refs/heads/main')) -Encoding ASCII
    Assert-True ((Get-FlintInstallCommit $clone) -ceq ('b' * 40)) 'Find a branch that git gc packed.'
    Set-Content -LiteralPath $head -Value ('d' * 40) -Encoding ASCII
    Assert-True ((Get-FlintInstallCommit $clone) -ceq ('d' * 40)) 'Read a detached HEAD.'
    # Git writes ref names as UTF-8 without a byte order mark; a branch name can hold + and other letters.
    Set-Content -LiteralPath $head -Encoding Byte -Value ([byte[]](@([int[]][char[]]'ref: refs/heads/feature/a+caf') + @(195, 169)))
    Set-Content -LiteralPath (Join-Path $clone ('.git\refs\heads\feature\a+caf' + [char]233)) -Value ('e' * 40) -Encoding ASCII
    Assert-True ((Get-FlintInstallCommit $clone) -ceq ('e' * 40)) 'Follow a branch whose name holds + and a non-ASCII letter.'
    Set-Content -LiteralPath $head -Value 'ref: refs/heads/feature/a|b' -Encoding ASCII
    Add-Content -LiteralPath (Join-Path $clone '.git\packed-refs') -Value (('f' * 40) + ' refs/heads/feature/a|b') -Encoding ASCII
    Assert-True ((Get-FlintInstallCommit $clone) -ceq ('f' * 40)) 'Find a packed branch whose name cannot be a Windows file name.'
    Set-Content -LiteralPath $head -Value 'ref: refs/heads/../../../outside' -Encoding ASCII
    Assert-True ($null -eq (Get-FlintInstallCommit $clone) -and $null -eq (Get-FlintInstallCommit $WorkRoot)) 'Record no commit for a reference outside the clone or outside a clone.'
    for ($i = 0; $i -lt $events.Count; $i++) {
        Assert-True ($events[$i].sequence -eq ($i + 1) -and $events[$i].session_id -ceq $Session.Id) 'Keep one session ID and a continuous sequence in the trajectory.'
        Assert-True ($events[$i].elapsed_ms -ge 0) 'Keep elapsed time nonnegative after resume.'
    }
    Assert-True (@(Get-ChildItem -LiteralPath $directory -Filter *.jsonl).Count -eq 1) 'Do not create a new trajectory on resume.'
    Assert-Throws { Read-FlintSession '..\outside' $directory $WorkRoot } '*32-character session ID*'
    Assert-Throws { Read-FlintSession ('0' * 32) $directory $WorkRoot } '*not found*'
    Assert-Throws { Read-FlintSession $Session.Id $directory $TestRoot } '*original working directory*'
    Write-FlintEvent $resumed 'user_input' @{ text = 'An unfinished turn.' }
    Assert-Throws { Read-FlintSession $resumed.Id $directory $WorkRoot } '*no saved checkpoint*'
    Write-FlintCheckpoint $resumed
    Add-Content -LiteralPath $resumed.TrajectoryPath -Value '{broken' -Encoding UTF8
    Assert-Throws { Read-FlintSession $resumed.Id $directory $WorkRoot } '*invalid JSON*'

    $unsupported = New-TestSession; $gap = New-TestSession
    Write-FlintEvent $unsupported 'session_checkpoint' @{ version = 1; root = $unsupported.Root; model = $unsupported.Model; state = @{ History = @() } }
    Assert-Throws { Read-FlintSession $unsupported.Id $directory $WorkRoot } '*no supported resume checkpoint*'
    $gap.History = @(@{ role = 'user'; content = 'First.' }, @{ role = 'user'; content = 'Second.' }); $gap.HistoryLogged = 1
    Write-FlintCheckpoint $gap
    Assert-Throws { Read-FlintSession $gap.Id $directory $WorkRoot } '*inconsistent*'
    $originalCommit = ${function:Get-FlintInstallCommit}
    function Get-FlintInstallCommit { return $null }
    try {
        $unversioned = New-TestSession
        $start = @(Get-TestEvents $unversioned.TrajectoryPath | Where-Object { $_.event -eq 'session_started' })[0]
        Assert-True ($null -ne $start -and 'flint_commit' -cnotin @($start.data.PSObject.Properties | ForEach-Object { $_.Name })) 'Leave out the commit when Flint does not run from a git clone.'
    } finally { Set-Item -Path function:Get-FlintInstallCommit -Value $originalCommit }
    Write-Host 'All session tests passed.'
} finally { Remove-TestFixture }
