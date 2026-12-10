#Requires -Version 5.1
. (Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'TestSupport.ps1')
function Read-Host { throw 'Workspace file tools must not request interactive confirmation.' }
try {
    $unicode = ConvertFrom-Json '"\u4f60\u597d"'
    $text = "alpha`r`n$unicode`r`nalpha"
    $created = Invoke-TestTool write_file @{ path = 'note.txt'; content = $text }
    Assert-True ($created.status -eq 'ok' -and $created.output -ceq 'Created, read back and verified: note.txt') ('Create a UTF-8 file directly and say so. ' + $created.output)
    Assert-True ((Invoke-TestTool read_file @{ path = 'note.txt' }).output -ceq $text) 'Round-trip Unicode and line endings.'
    foreach ($example in @(
        @{ old = 'alpha'; new = 'beta'; pattern = '*more than once*' },
        @{ old = ''; new = 'overwrite'; pattern = '*nonempty*' },
        @{ old = 'ALPHA'; new = 'beta'; pattern = '*not found*' }
    )) {
        $result = Invoke-TestTool edit_file @{ path = 'note.txt'; old_str = $example.old; new_str = $example.new }
        Assert-True ($result.status -eq 'error' -and $result.output -like $example.pattern) 'Reject ambiguous or stale replacement text.'
    }
    $edited = Invoke-TestTool edit_file @{ path = 'note.txt'; old_str = "alpha`r`n$unicode"; new_str = "beta`r`n$unicode" }
    Assert-True ($edited.status -eq 'ok' -and $edited.output -ceq 'Edited, read back and verified: note.txt') 'Verify an exact multiline replacement and say so.'
    Set-Content -LiteralPath (Join-Path $WorkRoot 'wipe.txt') -Value 'remove me' -Encoding UTF8 -NoNewline
    Assert-True ((Invoke-TestTool edit_file @{ path = 'wipe.txt'; old_str = 'remove me'; new_str = '' }).status -eq 'ok') 'Verify an edit that makes the file empty.'
    $replaced = Invoke-TestTool write_file @{ path = 'note.txt'; content = "replacement`n$unicode" }
    Assert-True ($replaced.status -eq 'ok' -and $replaced.output -ceq ('Replaced an existing file of ' + ("beta`r`n$unicode`r`nalpha").Length + ' characters, read back and verified: note.txt')) ('Overwrite a complete file and report the replaced size. ' + $replaced.output)
    # Reads and searches of a file of at most 8 MiB, and json_path reads, run in the main process. Larger files and
    # listings can take unbounded work, so they keep a worker's time budget and immediate stop.
    Set-Content -LiteralPath (Join-Path $WorkRoot 'medium.txt') -Value ('x' * 262145 + "`nneedle") -Encoding ASCII -NoNewline
    Set-Content -LiteralPath (Join-Path $WorkRoot 'large.txt') -Value ('x' * 8388609) -Encoding ASCII -NoNewline
    Set-Content -LiteralPath (Join-Path $WorkRoot 'large.json') -Value ('{"status":{"phase":"Running"},"padding":"' + ('x' * 262145) + '"}') -Encoding ASCII -NoNewline
    $originalWorker = $Session.WorkerPath
    $Session.WorkerPath = Join-Path $TestRoot 'missing-worker.ps1'
    try {
        $selected = Invoke-TestTool read_file @{ path = 'large.json'; json_path = 'status.phase' }
        $timing = @(Get-TestEvents | Where-Object { $_.event -eq 'tool_finished' -and $_.data.name -eq 'read_file' })[-1].timing
        Assert-True ($selected.status -eq 'ok' -and $selected.output -ceq 'Running' -and $null -ne $timing.in_process_ms) ('Read part of a large JSON file without a worker process: ' + $selected.output)
        Assert-True ((Invoke-TestTool read_file @{ path = 'note.txt' }).status -eq 'ok') 'Read a small file without a worker process.'
        $page = Invoke-TestTool read_file @{ path = 'medium.txt'; start_line = 2 }
        Assert-True ($page.status -eq 'ok' -and $page.output -ceq "needle`n" -and $page.line_endings_normalized) ('Read a page of a file over 256 KiB without a worker process: ' + $page.output)
        foreach ($file in @('note.txt', 'medium.txt')) {
            $found = Invoke-TestTool search_text @{ path = $file; keyword = @{ 'note.txt' = 'replacement'; 'medium.txt' = 'needle' }[$file] }
            $timing = @(Get-TestEvents | Where-Object { $_.event -eq 'tool_finished' -and $_.data.name -eq 'search_text' })[-1].timing
            Assert-True ($found.status -eq 'ok' -and $found.matches_returned -eq 1 -and $null -ne $timing.in_process_ms) ('Search a file without a worker process: ' + $file + ' ' + $found.output)
        }
        foreach ($call in @(
            @{ name = 'read_file'; arguments = @{ path = 'large.txt' } },
            @{ name = 'list_files'; arguments = @{ path = '.' } },
            @{ name = 'search_text'; arguments = @{ path = 'large.txt'; keyword = 'needle' } }
        )) { Assert-True ((Invoke-TestTool $call.name $call.arguments).status -ne 'ok') ('Keep potentially long work in a worker process: ' + $call.name) }
    } finally { $Session.WorkerPath = $originalWorker }
    $reads = @(Get-TestEvents | Where-Object { $_.event -eq 'tool_finished' -and $_.data.name -eq 'read_file' })
    Assert-True ($null -ne $reads[-2].timing.in_process_ms -and $null -eq $reads[-2].timing.worker) 'Record the in-process time of a small read.'
    Assert-True ((Invoke-TestTool read_file @{ path = 'large.txt' }).status -eq 'ok') 'Read a large file through a worker.'
    $large = @(Get-TestEvents | Where-Object { $_.event -eq 'tool_finished' -and $_.data.name -eq 'read_file' })[-1]
    Assert-True ($null -eq $large.timing.in_process_ms -and $null -ne $large.timing.worker) 'Record the worker time of a large read.'
    $found = Invoke-TestTool search_text @{ path = 'large.txt'; keyword = 'x' }
    $large = @(Get-TestEvents | Where-Object { $_.event -eq 'tool_finished' -and $_.data.name -eq 'search_text' })[-1]
    Assert-True ($found.status -eq 'ok' -and $found.matches_returned -eq 1 -and $null -ne $large.timing.worker) 'Search a large file through a worker.'
    Assert-True ((Invoke-TestTool read_file @{ path = 'note.txt' }).output -ceq "replacement`n$unicode") 'Verify the complete replacement.'
    Assert-True ((Invoke-TestTool write_file @{ path = 'note.txt'; content = '' }).status -eq 'ok') 'Allow an explicit empty replacement.'
    Assert-True ((Invoke-TestTool read_file @{ path = 'note.txt' }).output -ceq '') 'Verify the existing file was emptied.'
    # A caught error keeps its details in the trajectory; the model gets the message once, in output.
    $missing = Invoke-TestTool read_file @{ path = 'large.json'; json_path = 'status.ready' }
    $finished = @(Get-TestEvents | Where-Object { $_.event -eq 'tool_finished' -and $_.data.name -eq 'read_file' })[-1].data.result
    Assert-True ($missing.status -eq 'error' -and $missing.output -like '*has no property ready*' -and @($missing.Keys) -notcontains 'failure' -and
        $finished.failure.message -ceq $missing.output -and $finished.failure.script_stack_trace -like '*Select-FlintJsonValue*') ('Keep error details in the trajectory, out of the model''s result: ' + (ConvertTo-Json -InputObject $missing -Compress))
    Assert-True ((Invoke-TestTool edit_file @{ path = 'missing.txt'; old_str = ''; new_str = 'content' }).output -like '*Use write_file*') 'Direct new-file creation to write_file.'
    Assert-True ((Invoke-TestTool write_file @{ path = 'missing\file.txt'; content = 'content' }).status -eq 'error') 'Require an existing parent directory.'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $WorkRoot 'missing'))) 'Do not create a directory as a side effect.'
    Assert-True ((Invoke-TestTool write_file @{ path = 'note.txt'; content = ('x' * 65537) }).status -eq 'error') 'Reject oversized replacement content before writing.'
    Assert-True ((Invoke-TestTool read_file @{ path = 'note.txt' }).output -ceq '') 'Preserve the file after a rejected write.'
    New-Item -ItemType Directory -Path (Join-Path $WorkRoot 'child') | Out-Null
    $listResult = Invoke-TestTool list_files @{ path = '.' }
    Assert-True ($listResult.status -eq 'ok') ('List directory: ' + $listResult.output)
    $listing = ConvertFrom-Json $listResult.output
    Assert-True ('note.txt' -in $listing.entries -and 'child/' -in $listing.entries) 'List immediate entries.'
    $listResult = Invoke-TestTool list_files @{ path = 'child' }
    Assert-True ($listResult.status -eq 'ok') ('List empty directory: ' + $listResult.output)
    Assert-True ((ConvertFrom-Json $listResult.output).entries.Count -eq 0) 'Return an empty array for an empty directory.'

    foreach ($path in @('\\server\share', 'C:relative.txt', 'note.txt:secret', 'note*', 'NUL', 'child.\file', '.env', '.kube\config', '.azure\config', '.git\config', '.flint\trajectories', '.flint\permissions\session\azure.json', 'key.pem')) {
        $result = Invoke-TestTool read_file @{ path = $path }
        Assert-True ($result.status -eq 'error') "Reject unsafe or protected path: $path"
    }
    Set-Content -LiteralPath (Join-Path $WorkRoot 'long.txt') -Value (('x' * 40000) + ' tail-marker test-api-key') -Encoding UTF8 -NoNewline
    $null = Invoke-TestTool read_file @{ path = 'long.txt' }
    $trajectory = Get-Content -LiteralPath $Session.TrajectoryPath -Raw -Encoding UTF8
    Assert-True (-not $trajectory.Contains('tail-marker') -and -not $trajectory.Contains('test-api-key')) 'Log only the bounded redacted page, not unread file content.'
    $customConfig = Join-Path $WorkRoot 'custom-config.txt'
    Set-Content -LiteralPath $customConfig -Value 'protected'
    $Session.ProtectedPaths += $customConfig
    Assert-True ((Invoke-TestTool read_file @{ path = 'custom-config.txt' }).status -eq 'error') 'Protect explicitly configured paths regardless of their filename.'
    foreach ($path in @('.env', 'custom-config.txt')) {
        Assert-True ((Invoke-TestTool write_file @{ path = $path; content = 'replacement' }).status -eq 'error') 'Apply path and credential protection to direct writes.'
    }
    Assert-True ((Invoke-TestTool write_file @{ path = '..\escape.txt'; content = 'replacement' }).status -eq 'approval_required') 'Require directory consent outside the workspace.'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $TestRoot 'escape.txt'))) 'Never write outside the workspace without authorization.'
    Assert-True ((Get-Content -LiteralPath $customConfig -Raw).Trim() -ceq 'protected') 'Do not overwrite a protected file.'
    foreach ($arguments in @('{broken', 'null', '[]', '[{}]', '"text"', '{"path":12}', '{"path":"note.txt","extra":"x"}', '{"Path":"note.txt"}')) {
        Assert-True ((Invoke-AgentTool $Session 'read_file' $arguments).status -eq 'error') 'Enforce exact structured parameters.'
    }
    Assert-True ((Invoke-AgentTool $Session 'run_shell' '{}').output -like '*Unknown tool*') 'Do not expose a shell tool.'
    foreach ($arguments in @('{"path":"note.txt"}', '{"path":"note.txt","content":null}', '{"path":"note.txt","content":23}', '{"path":"note.txt","content":"text","append":true}')) {
        Assert-True ((Invoke-AgentTool $Session 'write_file' $arguments).status -eq 'error') 'Enforce the complete write_file schema.'
    }
    $safe = Protect-FlintText $Session 'api_key="hidden-one" password=hidden-two Authorization: Bearer hidden-three https://host/?sig=hidden-four&x=1 test-api-key'
    foreach ($secret in @('hidden-one', 'hidden-two', 'hidden-three', 'hidden-four', 'test-api-key')) { Assert-True (-not $safe.Contains($secret)) "Redact $secret."
    }
    $begin = '-----BEGIN RSA ' + 'PRIVATE KEY-----'; $end = '-----END RSA ' + 'PRIVATE KEY-----'
    $safe = Protect-FlintText $Session ("whole:`n$begin`nkey-one-body`n$end`nbetween`ncut:`n$begin`nkey-two-body-cut-off")
    Assert-True ($safe -ceq "whole:`n[redacted private key]`nbetween`ncut:`n[redacted private key]") ('Redact whole private keys and a key that text cut off before its end: ' + $safe)
    # Tool arguments are refused only for Flint's own credentials, raw or JSON-escaped, never for credential-like field names.
    foreach ($arguments in @('{"content":"test-api-key"}', '{"content":"test-api-\u006bey"}', '{"content":"left\u001bright"}')) { Assert-True (Test-FlintUnsafeArguments $Session $arguments) ('Refuse arguments carrying the API key or a control character: ' + $arguments) }
    foreach ($arguments in @('{"content":"password: hunter2\ntoken: \"\""}', '{"content":"{\"secret\":{\"secretName\":\"tls\"}}"}', '{"content":"a\tb\r\nc \\u001b is text"}')) { Assert-True (-not (Test-FlintUnsafeArguments $Session $arguments)) ('Run configuration with credential-like names as written: ' + $arguments) }
    $cursorText = Protect-FlintText $Session '?$skiptoken=page2&token=hidden-token&access_token=hidden-access'
    Assert-True ($cursorText.Contains('$skiptoken=page2') -and -not $cursorText.Contains('hidden-token') -and -not $cursorText.Contains('hidden-access')) 'Preserve pagination cursors while redacting authentication tokens.'
    $json = ConvertTo-Json -InputObject (Protect-FlintValue $Session @{ items = @(@{ password = 'hidden-five'; text = 'safe' }); token = 'hidden-six' }) -Depth 16
    Assert-True (-not $json.Contains('hidden-five') -and -not $json.Contains('hidden-six')) 'Recursively redact nested credentials without corrupting JSON.'
    # A key with characters that JSON escapes is still found in the decoded text the tool would receive.
    $savedKey = $Session.ApiKey; $Session.ApiKey = 'key\seg"ment<1>'
    try { Assert-True (Test-FlintUnsafeArguments $Session (ConvertTo-Json -InputObject @{ content = 'x key\seg"ment<1> y' } -Compress)) 'Refuse a key that JSON escapes.' }
    finally { $Session.ApiKey = $savedKey }
    # Only Flint's own conversation items keep opaque reasoning; tool data that claims to be reasoning is redacted.
    $claimed = Protect-FlintValue $Session (ConvertTo-Json -InputObject @{ status = 'ok'; output = '{"type":"reasoning","encrypted_content":"password=hidden-nine"}' } -Compress)
    $issued = Protect-FlintValue $Session @{ type = 'reasoning'; encrypted_content = 'password=opaque-ten' }
    Assert-True (-not $claimed.Contains('hidden-nine') -and $issued.encrypted_content -ceq 'password=opaque-ten') 'Keep only service-issued reasoning unchanged.'
    foreach ($arrayJson in @('[]', '[{"password":"hidden-seven"}]', '["safe",{"token":"hidden-eight"}]')) {
        $safeArray = Protect-FlintValue $Session $arrayJson
        Assert-True ($safeArray.StartsWith('[') -and $safeArray.EndsWith(']') -and -not $safeArray.Contains('hidden-')) 'Preserve JSON array shape while redacting command output.'
    }
    # Exercise runtime protection against a temporary copy, never the active source tree.
    $runtimeRoot = New-TestRuntime (Join-Path $WorkRoot 'runtime')
    $originalWorker = $Session.WorkerPath
    $Session.WorkerPath = Join-Path $runtimeRoot 'tools\Worker.ps1'
    try {
        Assert-True ((Invoke-TestTool read_file @{ path = 'runtime\agent.ps1' }).status -eq 'ok') 'Allow reading runtime code.'
        foreach ($path in @('runtime\agent.ps1', 'runtime\lib\Loop.ps1', 'runtime\tools\Worker.ps1', 'runtime\tools\Commands.ps1')) {
            Assert-True ((Invoke-TestTool write_file @{ path = $path; content = 'changed' }).status -eq 'error') 'Block overwriting the running harness implementation.'
        }
        Assert-True ((Invoke-TestTool edit_file @{ path = 'runtime\agent.ps1'; old_str = '#Requires -Version 5.1'; new_str = '# Changed' }).status -eq 'error') 'Apply runtime protection to precise edits too.'
        # Installed plugins extend the reviewed rules, so they get the same protection as the harness.
        $null = New-TestPlugin (Join-Path $runtimeRoot 'plugins\example')
        Assert-True ((Invoke-TestTool read_file @{ path = 'runtime\plugins\example\guide.md' }).status -eq 'ok') 'Allow reading installed plugin guides.'
        foreach ($path in @('runtime\plugins\example\permissions\kubectl.json', 'runtime\plugins\example\guide.md', 'runtime\plugins\example.source.json')) {
            Assert-True ((Invoke-TestTool write_file @{ path = $path; content = 'changed' }).status -eq 'error') ('Block writing installed plugins: ' + $path)
        }
        Assert-True ((Invoke-TestTool create_directory @{ path = 'runtime\plugins\other' }).status -eq 'error') 'Block creating plugin directories.'
        Assert-True ((Invoke-TestTool write_file @{ path = 'runtime\notes.txt'; content = 'Workspace output' }).status -eq 'ok') 'Allow ordinary output files alongside runtime code.'
    } finally { $Session.WorkerPath = $originalWorker }
    Write-Host 'All file and security tests passed.'
} finally { Remove-TestFixture }
