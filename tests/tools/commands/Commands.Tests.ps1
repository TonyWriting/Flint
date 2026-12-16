#Requires -Version 5.1
. (Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'TestSupport.ps1')
$savedPath = $env:PATH
function Read-FlintCommandApproval { param($Session, $Invocation); return 'y' }
try {
    # Compile a local argv recorder with the Windows .NET compiler. No cloud tools or network are used.
    $source = Join-Path $TestRoot 'Recorder.cs'
    Set-Content -LiteralPath $source -Encoding UTF8 -Value @'
using System;
using System.Text;
using System.Threading;
class Recorder {
    static string Quote(string value) {
        var text = new StringBuilder("\"");
        foreach (char c in value) {
            if (c == '\\' || c == '"') text.Append('\\');
            text.Append(c);
        }
        return text.Append('"').ToString();
    }
    static int Main(string[] args) {
        Console.OutputEncoding = new UTF8Encoding(false);
        if (Environment.GetEnvironmentVariable("FLINT_MODEL_API_KEY") != null) return 98;
        if (args.Length > 0 && args[0] == "fail") { Console.Write("partial"); Console.Error.Write("failure"); return 7; }
        if (args.Length > 0 && args[0] == "empty") return 0;
        if (args.Length > 0 && args[0] == "sleep") Thread.Sleep(30000);
        if (args.Length > 0 && args[0] == "exec") {
            // A program inside the pod prints its own device-code prompt; kubectl itself is signed in.
            Console.Error.WriteLine("To sign in, use a web browser to open the page https://login.example.com/device and enter the code REMOTE42 to authenticate.");
            Console.Error.Flush();
            Thread.Sleep(2000);
            Console.Write("remote output");
            return 0;
        }
        string marker = System.IO.Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "signed-in.marker");
        string approval = System.IO.Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "approve-sign-in.marker");
        if (Array.Exists(args, a => a.Contains("signin-cluster") || a.Contains("flaky-cluster") || a.Contains("partial-cluster"))) {
            // Mimic a credential plugin: print a device-code prompt and wait until the user signs in,
            // which the test signals with an approval file. The sign-in is then cached in a marker.
            bool signedInNow = false;
            if (!System.IO.File.Exists(marker)) {
                signedInNow = true;
                Console.Error.WriteLine("To sign in, use a web browser to open the page https://login.example.com/device and enter the code FIXTURE42 to authenticate.");
                Console.Error.Flush();
                for (int i = 0; i < 300 && !System.IO.File.Exists(approval); i++) Thread.Sleep(100);
                if (!System.IO.File.Exists(approval)) return 1;
                System.IO.File.Delete(approval);
                System.IO.File.WriteAllText(marker, "signed in");
                // The partial cluster signs in but cannot reach its API server on this run.
                if (Array.Exists(args, a => a.Contains("partial-cluster"))) { Console.Error.WriteLine("Unable to connect to the server."); return 1; }
            }
            // On the first run after signing in, the flaky cluster fails once with a transient error.
            string flaky = System.IO.Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "flaky-once.marker");
            if (!signedInNow && Array.Exists(args, a => a.Contains("flaky-cluster")) && !System.IO.File.Exists(flaky)) {
                System.IO.File.WriteAllText(flaky, "failed once");
                Console.Error.Write("Error from server (ServiceUnavailable): fixture transient failure");
                return 1;
            }
        }
        if (Array.Exists(args, a => a.Contains("noisy-cluster"))) {
            // A plugin that prints long diagnostics before its prompt; its sign-in never takes effect.
            for (int i = 0; i < 100; i++) Console.Error.WriteLine("diagnostic " + new string('d', 800));
            Console.Error.WriteLine("To sign in, use a web browser to open the page https://login.example.com/device and enter the code NOISY42 to authenticate.");
            Console.Error.Flush();
            for (int i = 0; i < 300 && !System.IO.File.Exists(approval); i++) Thread.Sleep(100);
            if (System.IO.File.Exists(approval)) System.IO.File.Delete(approval);
            Console.Error.WriteLine("Fixture sign-in failed.");
            return 1;
        }
        if (args.Length > 0 && args[0] == "hang") { Console.Error.WriteLine("Unable to connect to the server: fixture i/o timeout"); Console.Error.Flush(); Thread.Sleep(30000); return 1; }
        if (args.Length > 0 && args[0] == "large") {
            // Bounded lines let redirected readers publish output before EOF.
            string line = new string('x', 4096);
            for (int i = 0; i < 300; i++) Console.WriteLine(line);
            return 0;
        }
        if (args.Length > 0 && args[0] == "indented") {
            // kubectl prints indented JSON; nothing in this object needs redaction.
            Console.Write("{\n    \"kind\": \"Application\",\n    \"spec\": {\n        \"notes\": \"" + new string('n', 20000) + "\"\n    },\n    \"status\": {\n        \"applicationState\": \"Available\"\n    }\n}\n");
            return 0;
        }
        if (args.Length > 0 && args[0] == "duplicate") {
            // ConvertFrom-Json keeps only the last of duplicate keys, which hides the first value from redaction.
            Console.Write("{\n    \"kind\": \"Note\",\n    \"password\": \"private-dup-value\",\n    \"password\": \"[redacted]\"\n}\n");
            return 0;
        }
        if (args.Length > 0 && args[0] == "envwarn") {
            // JSON whose credential only structural redaction finds, with a warning on stderr.
            Console.Write("{\"env\":[{\"name\":\"DB_PASSWORD\",\"value\":\"private-env-stdout\"}]}");
            Console.Error.Write("Warning: fixture deprecation notice.");
            return 0;
        }
        if (args.Length > 1 && args[0] == "get" && args[1] == "deployments") {
            Console.Write("{\"kind\":\"DeploymentList\",\"metadata\":{\"continue\":\"next-page\"},\"items\":[{\"name\":\"first\",\"padding\":\"" + new string('x', 600000) + "\"},{\"name\":\"last-record\",\"password\":\"private-value\"}]}");
            Console.Error.Write("Fixture warning on stderr.");
            return 0;
        }
        Console.Write("[" + string.Join(",", Array.ConvertAll(args, Quote)) + "]");
        return 0;
    }
}
'@
    $executable = Join-Path $TestRoot 'kubectl.exe'
    $compiler = Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    & $compiler /nologo /target:exe ('/out:' + $executable) $source
    Assert-True ($LASTEXITCODE -eq 0) 'Compile the offline native command fixture.'
    $env:PATH = $TestRoot
    $savedKey = $env:FLINT_MODEL_API_KEY; $env:FLINT_MODEL_API_KEY = 'must-not-reach-command'
    try { $result = Invoke-TestTool run_command @{ executor = 'kubectl'; arguments = @('version', '--client') } } finally { $env:FLINT_MODEL_API_KEY = $savedKey }
    Assert-True ($result.status -eq 'ok' -and $result.output -ceq '["version","--client"]') ('Execute validated arguments in a constrained worker without inherited credentials. ' + $result.output)
    $finished = @(Get-Content -LiteralPath $Session.TrajectoryPath -Encoding UTF8 | ForEach-Object { ConvertFrom-Json -InputObject $_ } | Where-Object { $_.event -eq 'tool_finished' })[-1]
    $timing = $finished.timing
    Assert-True ($timing.total_ms -ge $timing.process_ms -and $timing.process_ms -ge $timing.worker.run_ms -and $timing.worker.load_ms -gt 0 -and
        $timing.worker.run_ms -ge $timing.worker.call_ms -and $timing.worker.call_ms -gt 0 -and $null -ne $timing.read_ms) 'Record where a command call spends its time.'
    Assert-True ($null -eq $result.timing -and $null -eq $finished.data.result.timing -and $result.duration_ms -eq $timing.total_ms) 'Keep timings in the trajectory, out of the result the model reads.'
    $unicode = ConvertFrom-Json '"\u4f60\u597d"'
    $tokens = @('echo', '', 'a b', 'a"b', 'C:\path with spaces\', 'x\\"y', 'a&b|c>file', '%PATH%', '!value!', '$(whoami)', $unicode)
    $result = Invoke-TestTool run_command @{ executor = 'kubectl'; arguments = $tokens }
    $actual = ConvertFrom-Json -InputObject $result.output
    Assert-True ($result.status -eq 'ok' -and $actual.Count -eq $tokens.Count) ('Preserve the native argument array. ' + $result.output)
    for ($i = 0; $i -lt $tokens.Count; $i++) { Assert-True ($actual[$i] -ceq $tokens[$i]) ('Preserve literal argument ' + $i) }
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $WorkRoot 'file'))) 'Metacharacters must not reach a command shell.'
    $result = Invoke-TestTool run_command @{ executor = 'kubectl'; arguments = @('fail') }
    Assert-True ($result.status -eq 'error' -and $result.exit_code -eq 7 -and $result.output.Contains('partial') -and $result.output.Contains('failure')) 'Keep native exit codes and both output streams.'
    Assert-True ((Invoke-TestTool run_command @{ executor = 'kubectl'; arguments = @('empty') }).output -ceq '') 'Allow empty successful command output.'
    $result = Invoke-TestTool run_command @{ executor = 'kubectl'; arguments = @('get', 'deployments', '--context', 'cc-test', '--namespace', 'team', '--output', 'json') }
    Assert-True ($result.status -eq 'ok' -and $result.preview_truncated -and $result.output.Length -le 16384 -and -not $result.capture_incomplete) 'Save command output beyond the worker result limit before returning a bounded preview.'
    $saved = Get-Content -LiteralPath $result.result_path -Raw -Encoding UTF8
    $data = ConvertFrom-Json -InputObject $saved
    Assert-True ($data.items.Count -eq 2 -and $data.items[0].padding.Length -eq 600000 -and $data.items[1].name -ceq 'last-record') 'Preserve the complete Kubernetes JSON without mixing stderr into it.'
    Assert-True ($result.item_count -eq 2 -and $result.next_continue -ceq 'next-page') 'Expose Kubernetes list counts and continuation separately from previews.'
    Assert-True (-not $saved.Contains('private-value') -and $data.items[1].password -ceq '[redacted]') 'Apply the existing redaction before persisting command results.'
    Assert-True ((Get-Content -LiteralPath $result.stderr_result_path -Raw).Contains('Fixture warning')) 'Preserve diagnostic stderr separately.'
    $warned = Invoke-TestTool run_command @{ executor = 'kubectl'; arguments = @('envwarn') }
    Assert-True ($warned.status -eq 'ok' -and -not $warned.output.Contains('private-env-stdout') -and $warned.output.Contains('fixture deprecation notice') -and -not (Get-Content -LiteralPath $warned.result_path -Raw).Contains('private-env-stdout')) ('Keep structural redaction of JSON on stdout when stderr also has output: ' + $warned.output)
    $search = Invoke-TestTool search_text @{ path = $result.result_path; keyword = 'last-record' }
    Assert-True ($search.status -eq 'ok' -and $search.matches_returned -eq 1) 'Search the saved command response past the preview boundary.'
    # The model searches what it saw in the preview, so the saved file keeps kubectl's own lines, indented by 2 spaces.
    $result = Invoke-TestTool run_command @{ executor = 'kubectl'; arguments = @('indented') }
    $saved = Get-Content -LiteralPath $result.result_path -Raw -Encoding UTF8
    $search = Invoke-TestTool search_text @{ path = $result.result_path; keyword = '"status": {' }
    Assert-True ($result.preview_truncated -and $saved.StartsWith($result.output) -and $saved.StartsWith("{`n  `"kind`": `"Application`",`n  `"spec`": {`n    `"notes`": `"nnn") -and
        $saved.EndsWith("`n  `"status`": {`n    `"applicationState`": `"Available`"`n  }`n}") -and $search.matches_returned -eq 1) ('Save kubectl JSON line for line, indented by 2 spaces, when nothing needs redaction. ' + $saved.Substring(0, 80))
    $result = Invoke-TestTool run_command @{ executor = 'kubectl'; arguments = @('duplicate') }
    $saved = Get-Content -LiteralPath $result.result_path -Raw -Encoding UTF8
    Assert-True ($result.status -eq 'ok' -and -not $saved.Contains('private-dup-value') -and -not $result.output.Contains('private-dup-value')) 'Never save or return a value that a duplicate key hides from redaction.'
    Assert-True (-not ([string](Protect-FlintValue $null '{"password":"private-dup-value","password":"[redacted]"}')).Contains('private-dup-value')) 'Never return JSON text whose duplicate keys hide a value from redaction.'
    # One pass must be enough: a terminal sequence removed from a field name must not hide a credential field.
    Assert-True (-not ([string](Protect-FlintValue $null '{"pass\u001b[0mword":"private-ansi-value"}')).Contains('private-ansi-value')) 'Redact a credential field whose name hides behind a terminal sequence.'
    Assert-True (-not ([string](Protect-FlintValue $null '--patch={"pass\u0077ord":"private-option-value"}')).Contains('private-option-value')) 'Redact credential fields in JSON written as an option value.'
    Assert-True (-not ([string](Protect-FlintValue $null '--patch= {"pass\u0077ord":"private-space-value"}')).Contains('private-space-value')) 'Redact JSON option values that start with whitespace.'
    # Values that hold no redaction marker skip the full redaction, so Flint's own credentials must still be caught there.
    $plain = ConvertTo-Json -InputObject (Protect-FlintValue $null @{ list = @('kept', 'Zq9-plain-credential'); note = 'id Zq9-plain-credential'; count = 3 } -Secrets @('Zq9-plain-credential')) -Depth 8 -Compress
    Assert-True (-not $plain.Contains('Zq9-plain-credential') -and $plain.Contains('"kept"') -and $plain.Contains('"count":3')) ('Redact a credential that holds no marker inside arrays and objects: ' + $plain)
    # Kubernetes keeps an environment variable's name and value in sibling fields.
    $pod = ConvertTo-Json -InputObject (Protect-FlintValue $null (ConvertFrom-Json '{"env":[{"name":"DB_PASSWORD","value":"private-env-value"},{"name":"LOG_LEVEL","value":"debug"},{"name":"API_TOKEN","valueFrom":{"secretKeyRef":{"name":"app","key":"token"}}}]}') -Untrusted) -Depth 8 -Compress
    Assert-True (-not $pod.Contains('private-env-value') -and $pod.Contains('"debug"') -and $pod.Contains('"secretKeyRef":{"name":"app","key":"token"}')) ('Redact the value of an environment variable named like a credential: ' + $pod)
    # In text, such as YAML or several JSON values printed by jsonpath, the pair is redacted by the same names.
    $yaml = @('    env:', '    - name: DB_PASSWORD', '      value: private-yaml-value', '    - name: LOG_LEVEL', '      value: debug', '    - name: "CLIENT_SECRET"',
        '      value: "private-quoted-value"', '    - name: TOKEN_ENDPOINT', '      value: https://login.example.com/token', '    - name: API_KEY',
        '      valueFrom:', '        secretKeyRef:', '          name: app', '    secretName: db-credentials', '    value: kept-unrelated-value', '    - display-name: DB_PASSWORD',
        '      value: kept-display-setting', 'name: SIGNATURE', 'value: private-first-line') -join "`n"
    $safeYaml = Protect-FlintText $null $yaml
    Assert-True (-not $safeYaml.Contains('private-yaml-value') -and -not $safeYaml.Contains('private-quoted-value') -and $safeYaml.Contains('value: debug') -and
        $safeYaml.Contains('value: https://login.example.com/token') -and $safeYaml.Contains('secretKeyRef') -and $safeYaml.Contains('kept-unrelated-value') -and
        $safeYaml.Contains('kept-display-setting') -and -not $safeYaml.Contains('private-first-line')) ('Redact environment variables named like credentials in YAML: ' + $safeYaml)
    $printed = Protect-FlintText $null ('{"name":"DB_PASSWORD","value":"private-va\"lue"} {"name":"LOG_LEVEL","value":"debug"} {"name":"nextToken","value":"page-2"}' + "`r`n" + '{"name": "GITHUB_TOKEN", "value": "private-spaced-value"}')
    Assert-True (-not $printed.Contains('private-va') -and -not $printed.Contains('private-spaced-value') -and $printed.Contains('"value":"debug"') -and $printed.Contains('"value":"page-2"')) ('Redact environment variables named like credentials in JSON inside text: ' + $printed)
    # Any prefix counts, as in a field name; a value that holds a key-value pair or is cut off by an output limit goes whole.
    $prefixed = Protect-FlintText $null ('{"name":"ConnectionStrings:Password","value":"private-colon-value"} {}' + "`n" + '- name: ConnectionStrings:Password' + "`n" + '  value: private-yaml-colon')
    $nested = Protect-FlintText $null '{"name":"DB_PASSWORD","value":"prefix password: part suffix-private"} {}'
    $cut = Protect-FlintText $null '{"name":"LOG_LEVEL","value":"debug"} {"name":"DB_PASSWORD","value":"private-cut-val'
    Assert-True (-not $prefixed.Contains('private-colon-value') -and -not $prefixed.Contains('private-yaml-colon') -and -not $nested.Contains('suffix-private') -and
        -not $cut.Contains('private-cut-val') -and $cut.Contains('"value":"debug"')) ('Redact pairs with any name prefix, a key-value pair inside, or a cut-off value: ' + $prefixed + ' | ' + $nested + ' | ' + $cut)
    # A Secret keeps its keys, so the model can see what it holds, but never its values.
    $secret = ConvertTo-Json -InputObject (Protect-FlintValue $null (ConvertFrom-Json '{"kind":"List","items":[{"kind":"Secret","metadata":{"name":"tls"},"data":{"tls.key":"cHJpdmF0ZS1kYXRh"},"stringData":{"note":"private-string-data"}}]}') -Untrusted) -Depth 8 -Compress
    Assert-True (-not $secret.Contains('cHJpdmF0ZS1kYXRh') -and -not $secret.Contains('private-string-data') -and $secret.Contains('"tls.key":"[redacted]"') -and $secret.Contains('"name":"tls"')) ('Redact every value of a Secret and keep its keys: ' + $secret)
    $camel = ConvertTo-Json -InputObject (Protect-FlintValue $null (ConvertFrom-Json '{"dbPassword":"private-camel-value","appSecret":"private-app-secret","$skipToken":"page-2","nextToken":"page-3"}') -Untrusted) -Compress
    # A control sequence in the sibling name or kind does not hide them, and dictionaries are handled like decoded JSON.
    $escape = [string][char]27
    $hidden = ConvertTo-Json -InputObject (Protect-FlintValue $null @(@{ name = ('DB_PASS' + $escape + '[0mWORD'); value = 'private-esc-value' }, @{ kind = ('Se' + $escape + '[0mcret'); data = @{ note = 'private-dictionary-data' } })) -Depth 8 -Compress
    Assert-True (-not $hidden.Contains('private-esc-value') -and -not $hidden.Contains('private-dictionary-data') -and $hidden.Contains('"note":"[redacted]"')) ('Redact through control sequences and in dictionaries: ' + $hidden)
    $keys = ConvertTo-Json -InputObject (Protect-FlintValue $null @(@{ name = 'DB_PASSWORD'; ('val' + $escape + '[0mue') = 'private-key-value' }, @{ kind = 'Secret'; ('da' + $escape + '[0mta') = @{ note = 'private-key-data' } })) -Depth 8 -Compress
    Assert-True (-not $keys.Contains('private-key-value') -and -not $keys.Contains('private-key-data')) ('Redact a value or data field whose own name hides behind a control sequence: ' + $keys)
    Assert-True (-not $camel.Contains('private-camel-value') -and -not $camel.Contains('private-app-secret') -and $camel.Contains('page-2') -and $camel.Contains('page-3')) ('Redact camelCase password and secret fields, and keep paging tokens: ' + $camel)
    Assert-True ((Protect-FlintValue $null '--overrides={"spec":{"replicas":2}}') -ceq '--overrides={"spec":{"replicas":2}}') 'Keep an option value without credentials as written.'
    Assert-True (-not ([string](Protect-FlintValue $null '--password=[private-bracket-value]')).Contains('private-bracket-value')) 'Keep text redaction for an option value that is not JSON.'
    $split = '{"note":"' + $Session.ApiKey.Substring(0, 4) + '\u001b[0m' + $Session.ApiKey.Substring(4) + '"}'
    Assert-True ($Session.ApiKey.Length -gt 4 -and -not ([string](Protect-FlintValue $Session $split)).Contains($Session.ApiKey)) 'Redact Flint''s credential when a terminal sequence splits it.'
    $patch = '[{"op":"test","path":"/metadata/resourceVersion","value":"15"},{"op":"replace","path":"/spec/workload/0/manifest/spec/replicas","value":6}]'
    $result = Invoke-TestTool run_command @{ executor = 'kubectl'; arguments = @('patch', 'deployments', 'demo', '--context', 'cc-test', '--namespace', 'team', '--type=json', '--patch', $patch) }
    Assert-True ($result.status -eq 'ok' -and $result.verification_required -and -not $result.outcome_unknown) 'Require state verification after a successful scoped mutation.'
    $actual = ConvertFrom-Json -InputObject $result.output
    Assert-True ($actual[-1] -ceq $patch) 'Pass the reviewed JSON patch to the native process without shell interpolation.'
    # A read that a rule allows changes nothing, so it needs no verification.
    $listed = Invoke-TestTool run_command @{ executor = 'kubectl'; arguments = @('get', 'pods', '--context', 'cc-test', '--namespace', 'team') }
    Assert-True ($listed.status -eq 'ok' -and -not $listed.verification_required) ('Run a read-only rule without asking for verification. ' + $listed.output)
    $result = Invoke-TestTool run_command @{ executor = 'kubectl'; arguments = @('cordon', 'node-1', '--context', 'cc-test') }
    Assert-True ($result.status -eq 'ok' -and $result.verification_required -and -not $result.outcome_unknown) ('Require state verification after a node change. ' + $result.output)
    # A credential plugin waiting for a device-code sign-in stops at the prompt instead of running into the timeout.
    $marker = Join-Path $TestRoot 'signed-in.marker'; $approval = Join-Path $TestRoot 'approve-sign-in.marker'
    function Reset-TestSignIn { foreach ($path in @($marker, $approval)) { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue } }
    function Get-TestSignIns { return @(Get-Content -LiteralPath $Session.TrajectoryPath -Encoding UTF8 | ForEach-Object { ConvertFrom-Json -InputObject $_ } | Where-Object { $_.event -eq 'command_sign_in' }) }
    $read = @('get', 'pods', '--context', 'signin-cluster', '--namespace', 'team')
    $prompted = Invoke-TestTool run_command @{ executor = 'kubectl'; arguments = $read }
    Assert-True ($prompted.status -eq 'sign_in_required' -and $prompted.duration_ms -lt 15000 -and $prompted.output.Contains('not a network or service failure')) ('Stop at a sign-in prompt and explain it without a terminal. ' + $prompted.output)
    Assert-True (@(Get-TestSignIns).Count -eq 1 -and -not @(Get-TestSignIns)[0].data.finished -and -not (Test-Path -LiteralPath $marker)) 'Never sign in without an answer from the user.'
    # The approval file stands for the user completing the sign-in in a browser.
    $script:SignInAnswers = 0; $script:SignInArguments = @()
    function Read-FlintSignInApproval { param($Session, $Executor, $Arguments); $script:SignInAnswers++; $script:SignInArguments = $Arguments; Set-Content -LiteralPath $approval -Value 'y'; return 'y' }
    # The fixture exits 98 when it sees this variable, so a clean sign-in also proves Flint's own credentials stay hidden.
    $savedKey = $env:FLINT_MODEL_API_KEY; $env:FLINT_MODEL_API_KEY = 'must-not-reach-sign-in'
    try { $signedIn = Invoke-TestTool run_command @{ executor = 'kubectl'; arguments = $read } } finally { $env:FLINT_MODEL_API_KEY = $savedKey }
    Assert-True ($signedIn.status -eq 'ok' -and $signedIn.output.Contains('signin-cluster') -and $script:SignInAnswers -eq 1) ('Sign in when the user agrees, then run the read again. ' + $signedIn.output)
    Assert-True (@(Get-TestSignIns)[-1].data.exit_code -eq 0) 'Run the sign-in without Flint''s own credentials.'
    Assert-True (($script:SignInArguments -join ' ') -ceq ($read -join ' ')) 'Sign in with the original read, so kubectl itself chooses the credentials.'
    Reset-TestSignIn
    # A read that signs in starts over with the normal retries for transient errors.
    $flaky = Invoke-TestTool run_command @{ executor = 'kubectl'; arguments = @('get', 'pods', '--context', 'flaky-cluster', '--namespace', 'team') }
    $retries = @(Get-Content -LiteralPath $Session.TrajectoryPath -Encoding UTF8 | ForEach-Object { ConvertFrom-Json -InputObject $_ } | Where-Object { $_.event -eq 'tool_retry' })
    Assert-True ($flaky.status -eq 'ok' -and $flaky.output.Contains('flaky-cluster') -and $retries.Count -eq 1) ('Retry a transient error after signing in. ' + $flaky.output)
    Reset-TestSignIn
    # A sign-in read that exits with an error can still have signed in, so the read runs again and shows the real state.
    $partial = Invoke-TestTool run_command @{ executor = 'kubectl'; arguments = @('get', 'pods', '--context', 'partial-cluster', '--namespace', 'team') }
    Assert-True ($partial.status -eq 'ok' -and $partial.output.Contains('partial-cluster') -and @(Get-TestSignIns)[-1].data.exit_code -eq 1) ('Run a read again after a sign-in that exited with an error. ' + $partial.output)
    Reset-TestSignIn
    $noisy = Invoke-TestTool run_command @{ executor = 'kubectl'; arguments = @('get', 'pods', '--context', 'noisy-cluster', '--namespace', 'team') }
    Assert-True ($noisy.status -eq 'sign_in_required' -and $noisy.duration_ms -lt 20000 -and $noisy.output.Contains('did not take effect')) ('Find a prompt after long stderr diagnostics, and report a sign-in that did not take effect. ' + $noisy.output)
    Reset-TestSignIn
    # Signing in by running a change again would change twice, so a change asks for a read first.
    $asked = $script:SignInAnswers
    $change = Invoke-TestTool run_command @{ executor = 'kubectl'; arguments = @('scale', 'deployments', 'demo', '--replicas=2', '--context', 'signin-cluster', '--namespace', 'team') }
    Assert-True ($change.status -eq 'sign_in_required' -and $change.outcome_unknown -and $change.output.Contains('Read the actual state first') -and $script:SignInAnswers -eq $asked -and -not (Test-Path -LiteralPath $marker)) ('Never repeat a change to sign in. ' + $change.output)
    Reset-TestSignIn
    # Parallel reads that stop at the prompt wait for the batch, ask once, and all run again after the sign-in.
    $asked = $script:SignInAnswers; $signIns = @(Get-TestSignIns).Count
    $calls = @(
        @{ type = 'function_call'; call_id = 'signin-a'; name = 'run_command'; arguments = (ConvertTo-Json -Compress @{ executor = 'kubectl'; arguments = @('get', 'pods', 'a', '--context', 'signin-cluster', '--namespace', 'team'); purpose = 'Read pod a.' }) },
        @{ type = 'function_call'; call_id = 'signin-b'; name = 'run_command'; arguments = (ConvertTo-Json -Compress @{ executor = 'kubectl'; arguments = @('get', 'pods', 'b', '--context', 'signin-cluster', '--namespace', 'team'); purpose = 'Read pod b.' }) }
    )
    Assert-True (@($calls | Where-Object { Get-FlintParallelCall $Session $_ }).Count -eq 2) 'Classify both sign-in reads for parallel execution.'
    $completed = @{}; $progress = @{ tool_count = 0 }
    Invoke-FlintParallelTools $Session $calls $completed $progress
    $outputs = @{}
    foreach ($item in $Session.History) { if ($item.type -eq 'function_call_output') { $outputs[$item.call_id] = ConvertFrom-Json $item.output } }
    Assert-True ($outputs['signin-a'].status -eq 'ok' -and $outputs['signin-a'].output.Contains('signin-cluster') -and $outputs['signin-b'].status -eq 'ok' -and
        $script:SignInAnswers -eq ($asked + 1) -and @(Get-TestSignIns).Count -eq ($signIns + 1) -and @(Get-TestSignIns)[-1].data.call_id -ceq 'signin-a') ('Sign in once for parallel reads, then run each again: ' + (ConvertTo-Json -InputObject $outputs -Compress))
    Reset-TestSignIn
    # A sign-in that does not take effect is reported once per read, without asking again.
    $asked = $script:SignInAnswers
    $noisyCalls = @(foreach ($name in @('a', 'b')) {
        @{ type = 'function_call'; call_id = ('noisy-' + $name); name = 'run_command'; arguments = (ConvertTo-Json -Compress @{ executor = 'kubectl'; arguments = @('get', 'pods', $name, '--context', 'noisy-cluster', '--namespace', 'team'); purpose = 'Read a pod.' }) }
    })
    Invoke-FlintParallelTools $Session $noisyCalls @{} @{ tool_count = 0 }
    $outputs = @{}
    foreach ($item in $Session.History) { if ($item.type -eq 'function_call_output') { $outputs[$item.call_id] = ConvertFrom-Json $item.output } }
    Assert-True ($outputs['noisy-a'].status -eq 'sign_in_required' -and $outputs['noisy-a'].output.Contains('did not take effect') -and $outputs['noisy-b'].output.Contains('did not take effect') -and
        $script:SignInAnswers -eq ($asked + 1)) ('Report a parallel sign-in that did not take effect: ' + $outputs['noisy-b'].output)
    Reset-TestSignIn
    # With two programs waiting, the fresh time budgets start after the last sign-in, and a stop during one sign-in
    # asks nothing more.
    $savedApproval = ${function:Read-FlintSignInApproval}; $savedSignIn = ${function:Invoke-FlintCommandSignIn}
    function New-HeldRead {
        param([string]$Executor, [string]$CallId)
        return @{ call = @{ call_id = $CallId }; plan = @{ invocation = @{ executor = $Executor; arguments = @('get', 'pods') } }; result = @{ status = 'sign_in_required'; output = 'prompt' }
            sign_in = $true; signed_in = $false; attempt = 1; deadline = [datetime]::UtcNow; next_attempt = [datetime]::UtcNow }
    }
    try {
        function Invoke-FlintCommandSignIn { param($Session, $Invocation) Start-Sleep -Milliseconds 1500; $script:SignedInAt = [datetime]::UtcNow; return @{ finished = $true; exit_code = 0 } }
        function Read-FlintSignInApproval { param($Session, $Executor, $Arguments) $script:AskedPrograms += $Executor; return 'y' }
        $script:AskedPrograms = @()
        $heldFirst = New-HeldRead 'kubectl' 'held-a'; $heldSecond = New-HeldRead 'other' 'held-b'
        Invoke-FlintParallelSignIn $Session @($heldFirst, $heldSecond)
        Assert-True (($script:AskedPrograms -join ',') -ceq 'kubectl,other' -and $null -eq $heldFirst.result -and $heldFirst.signed_in -and -not $heldFirst.sign_in -and
            $heldFirst.deadline -ge $script:SignedInAt.AddSeconds($Session.ToolTimeoutSec)) 'Start the fresh time budgets after the last sign-in.'
        function Read-FlintSignInApproval { param($Session, $Executor, $Arguments) $script:AskedPrograms += $Executor; $Session.StopRequested = $true; return $null }
        $script:AskedPrograms = @()
        $heldFirst = New-HeldRead 'kubectl' 'stop-a'; $heldSecond = New-HeldRead 'other' 'stop-b'
        Invoke-FlintParallelSignIn $Session @($heldFirst, $heldSecond)
        Assert-True (($script:AskedPrograms -join ',') -ceq 'kubectl' -and $heldSecond.result.output.Contains('did not complete the sign-in')) 'Ask no other program after a stop.'
    } finally {
        $Session.StopRequested = $false
        Set-Item -Path function:Read-FlintSignInApproval -Value $savedApproval
        Set-Item -Path function:Invoke-FlintCommandSignIn -Value $savedSignIn
    }
    # Answering n to the sign-in question ends the turn too: the user says next what to do instead.
    $signInApproval = ${function:Read-FlintSignInApproval}; $agentResponse = ${function:Invoke-AgentResponse}
    function Read-FlintSignInApproval { param($Session, $Executor, $Arguments) $script:SignInAnswers++; return Read-FlintYesNo $Session }
    function Read-Host { param($Prompt) return 'n' }
    $script:TurnRequests = 0
    function Invoke-AgentResponse {
        param($Session, $Payload)
        $script:TurnRequests++
        $call = @{ type = 'function_call'; call_id = 'signin-turn'; name = 'run_command'; arguments = (ConvertTo-Json -Compress @{ executor = 'kubectl'; arguments = $read; purpose = 'Read the pods.' }) }
        return @{ status = 'completed'; output = @($call) }
    }
    try {
        $asked = $script:SignInAnswers
        $turnAnswer = Invoke-AgentTurn $Session 'Read the pods.' 5
        $stopped = @(Get-TestEvents | Where-Object { $_.event -eq 'turn_stopped' })[-1]
        Assert-True ($null -eq $turnAnswer -and $script:TurnRequests -eq 1 -and $script:SignInAnswers -eq ($asked + 1) -and $stopped.data.reason -eq 'declined' -and -not (Test-Path -LiteralPath $marker)) 'End the turn when the user declines to sign in.'
        # Declining the sign-in a parallel batch offers ends the turn the same way, after asking once.
        function Invoke-AgentResponse {
            param($Session, $Payload)
            $script:TurnRequests++
            $pair = @(foreach ($name in @('a', 'b')) {
                @{ type = 'function_call'; call_id = ('declined-' + $name); name = 'run_command'; arguments = (ConvertTo-Json -Compress @{ executor = 'kubectl'; arguments = @('get', 'pods', $name, '--context', 'signin-cluster', '--namespace', 'team'); purpose = 'Read a pod.' }) }
            })
            return @{ status = 'completed'; output = $pair }
        }
        $asked = $script:SignInAnswers; $script:TurnRequests = 0
        $turnAnswer = Invoke-AgentTurn $Session 'Read two pods.' 5
        $stopped = @(Get-TestEvents | Where-Object { $_.event -eq 'turn_stopped' })[-1]
        $outputs = @{}
        foreach ($item in $Session.History) { if ($item.type -eq 'function_call_output') { $outputs[$item.call_id] = ConvertFrom-Json $item.output } }
        Assert-True ($null -eq $turnAnswer -and $script:TurnRequests -eq 1 -and $script:SignInAnswers -eq ($asked + 1) -and $stopped.data.reason -eq 'declined' -and
            $outputs['declined-b'].output.Contains('did not complete the sign-in') -and -not (Test-Path -LiteralPath $marker)) ('End the turn when the user declines a parallel sign-in: ' + $outputs['declined-b'].output)
    } finally {
        Set-Item -Path function:Read-FlintSignInApproval -Value $signInApproval
        Set-Item -Path function:Invoke-AgentResponse -Value $agentResponse
        Remove-Item -Path function:Read-Host
    }
    Reset-TestSignIn
    # Arguments after -- go to a program inside the pod, whose device-code prompt is its own output, not a kubectl sign-in.
    $remote = Invoke-TestTool run_command @{ executor = 'kubectl'; arguments = @('exec', 'demo', '--context', 'cc-test', '--namespace', 'team', '--', 'az', 'login') }
    Assert-True ($remote.status -eq 'ok' -and $remote.output.Contains('remote output') -and $remote.output.Contains('REMOTE42')) ('Do not treat a prompt from inside the pod as a kubectl sign-in. ' + $remote.output)
    # Stop kubectl before the worker deadline so its own output explains the timeout.
    $Session.ToolTimeoutSec = 10
    $hung = Invoke-TestTool run_command @{ executor = 'kubectl'; arguments = @('hang') }
    Assert-True ($hung.status -eq 'timeout' -and $hung.output.Contains('Unable to connect to the server')) ('Return what kubectl printed before a timeout. ' + $hung.output)
    $Session.ToolTimeoutSec = 2
    Assert-True ((Invoke-TestTool run_command @{ executor = 'kubectl'; arguments = @('sleep') }).status -eq 'timeout') 'Bound the entire worker and native process tree.'
    # Shared CI runners have taken more than 25 seconds to write this 1.2 MB. The output limit, not the time
    # budget, decides the result, so the budget only bounds a failing run.
    $Session.ToolTimeoutSec = 120
    $oversized = Invoke-TestTool run_command @{ executor = 'kubectl'; arguments = @('large') }
    Assert-True ($oversized.status -eq 'output_limit') ('Bound native output collection. Got ' + $oversized.status + ': ' + $oversized.output)
    Assert-True ((Invoke-TestTool run_command @{ executor = 'az'; arguments = @('version') }).status -eq 'error') 'Azure CLI cannot be used to bypass session authentication.'
    # A program must be a native executable: cmd.exe would parse the arguments of a wrapper script again.
    Set-Content -LiteralPath (Join-Path $TestRoot 'wrapped.cmd') -Value '@echo %*' -Encoding ASCII
    $Session.Commands['wrapped'] = New-FlintCommand @{ executor = 'wrapped'; environment = @(); sign_in_prompt = ''; rules = @(); source = 'core' }
    $wrapped = Invoke-TestTool run_command @{ executor = 'wrapped'; arguments = @('a&b') }
    Assert-True ($wrapped.status -eq 'error' -and $wrapped.output -like '*native executables*') ('Refuse a program that is a wrapper script. ' + $wrapped.output)
    $env:PATH = $WorkRoot
    Assert-True ((Invoke-TestTool run_command @{ executor = 'kubectl'; arguments = @('version', '--client') }).output -like '*kubectl*not found*') 'Report unavailable executors without launching anything.'
    Write-Host 'All command tests passed.'
} finally { $env:PATH = $savedPath; Remove-TestFixture }
