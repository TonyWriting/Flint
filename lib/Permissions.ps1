
function ConvertTo-FlintCommandDefinition {
    param($Document, [string]$Source)
    # A command definition names one program, what it is for, the calls of it that run without approval, the
    # environment variables that choose what it acts on, and the sign-in prompt it can print. Flint checks the structure
    # only: whether a rule's calls really leave everything unchanged is for the definition's authors to decide.
    if ($Document -isnot [pscustomobject] -or
        @($Document.PSObject.Properties.Name | Where-Object { $_ -cnotin @('version', 'executor', 'description', 'environment', 'sign_in_prompt', 'rules') }).Count -gt 0 -or
        $Document.version -ne 1 -or $Document.rules -isnot [array]) {
        throw 'A command definition needs version 1, executor and rules, and can add description, environment and sign_in_prompt.'
    }
    $executor = $Document.executor
    # azure and files name Flint's own approval lists.
    if ($executor -isnot [string] -or $executor -cnotmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$' -or $executor -in @('azure', 'files')) {
        throw "executor must be a program name of 1 to 64 letters, digits, '.', '_' or '-', other than azure and files."
    }
    # The model reads the description next to the program name in run_command.
    $description = ''
    if ($null -ne $Document.description) {
        if ($Document.description -isnot [string] -or [string]::IsNullOrWhiteSpace($Document.description) -or $Document.description.Length -gt 200 -or $Document.description -match '[\x00-\x1f\x7f]') {
            throw 'description must be a single line of 1 to 200 characters.'
        }
        $description = $Document.description
    }
    $environment = @()
    if ($null -ne $Document.environment) {
        if ($Document.environment -isnot [array] -or $Document.environment.Count -gt 16) { throw 'environment must be an array of at most 16 variable names.' }
        foreach ($name in $Document.environment) {
            if ($name -isnot [string] -or $name -cnotmatch '^[A-Za-z_][A-Za-z0-9_]{0,63}$') { throw ("environment has an invalid variable name '" + $name + "'.") }
            # The values are shown at approval and recorded in the trajectory, so a credential does not belong here.
            if ($name -match '(?i)(?:^|_)(?:keys?|tokens?|secrets?|password|passwd|pat|credentials?|auth|authorization|sig|signature)(?:_|$)|(?:key|token|secret|password|passwd|credentials?)$') {
                throw ("environment lists variables whose values are shown at approval and recorded; '" + $name + "' looks like a credential.")
            }
            if ($environment -contains $name) { throw ("environment repeats '" + $name + "'.") }
            $environment += $name
        }
    }
    $prompt = ''
    if ($null -ne $Document.sign_in_prompt) {
        if ($Document.sign_in_prompt -isnot [string] -or $Document.sign_in_prompt.Length -lt 1 -or $Document.sign_in_prompt.Length -gt 512) { throw 'sign_in_prompt must be a regular expression of 1 to 512 characters.' }
        try { $null = '' -match $Document.sign_in_prompt } catch { throw 'sign_in_prompt is not a valid regular expression.' }
        $prompt = $Document.sign_in_prompt
    }
    $entries = @()
    foreach ($rule in $Document.rules) {
        if ($rule -isnot [pscustomobject]) { throw 'Each rule must be an object.' }
        $fields = @($rule.PSObject.Properties.Name)
        if (@($fields | Where-Object { $_ -cnotin @('command', 'read_only', 'options', 'positionals') }).Count -gt 0 -or
            $rule.read_only -isnot [bool] -or -not $rule.read_only -or $rule.command -isnot [array] -or $rule.options -isnot [pscustomobject]) { throw 'Rules describe read-only calls: each needs command, options and read_only true.' }
        foreach ($word in $rule.command) { if ($word -isnot [string] -or $word -cnotmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') { throw 'Invalid rule command.' } }
        foreach ($property in $rule.options.PSObject.Properties) {
            $option = $property.Value
            if ($property.Name -cnotmatch '^--?[a-zA-Z][a-zA-Z0-9-]*$' -or $option -isnot [pscustomobject] -or
                @($option.PSObject.Properties.Name | Where-Object { $_ -cnotin @('required', 'values', 'pattern', 'switch') }).Count -gt 0) { throw 'Invalid rule option.' }
            foreach ($flag in @('required', 'switch')) { if ($flag -cin $option.PSObject.Properties.Name -and $option.$flag -isnot [bool]) { throw 'Rule flags must be boolean.' } }
            if ('values' -cin $option.PSObject.Properties.Name) {
                if ($option.values -isnot [array] -or $option.values.Count -eq 0) { throw 'Rule values must be a nonempty string array.' }
                foreach ($value in $option.values) { if ($value -isnot [string]) { throw 'Rule values must be strings.' } }
            }
            if ('pattern' -cin $option.PSObject.Properties.Name) {
                if ($option.pattern -isnot [string] -or -not $option.pattern.StartsWith('^') -or -not $option.pattern.EndsWith('$')) { throw 'Rule patterns must be anchored strings.' }
                $null = '' -cmatch $option.pattern
            }
        }
        if ($null -ne $rule.positionals) {
            if ($rule.positionals -isnot [pscustomobject] -or ($rule.positionals.max -isnot [int] -and $rule.positionals.max -isnot [long]) -or $rule.positionals.max -lt 0 -or $rule.positionals.max -gt 32 -or
                $rule.positionals.pattern -isnot [string] -or -not $rule.positionals.pattern.StartsWith('^') -or -not $rule.positionals.pattern.EndsWith('$') -or
                @($rule.positionals.PSObject.Properties.Name | Where-Object { $_ -cnotin @('max', 'pattern') }).Count -gt 0) { throw 'Invalid positional argument rule.' }
            $null = '' -cmatch $rule.positionals.pattern
        }
        # Every call has at least one argument, so a rule that allows none could never match.
        if ($rule.command.Count -eq 0 -and @($rule.options.PSObject.Properties).Count -eq 0 -and -not ($null -ne $rule.positionals -and $rule.positionals.max -gt 0)) {
            throw 'A rule must allow at least one argument: a command word, an option or a positional argument.'
        }
        $entries += @{ rule = $rule; source = $Source }
    }
    return @{ executor = $executor; description = $description; environment = $environment; sign_in_prompt = $prompt; rules = $entries; source = $Source }
}

function Read-FlintCommandDefinitionFile {
    param([string]$Path, [string]$Source)
    Assert-FlintNoLinkInPath $Path 'Command definitions cannot use symlinks or junctions.'
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw ('Command definition not found: ' + $Path) }
    if ((Get-Item -LiteralPath $Path).Length -gt 262144) { throw 'Command definitions are limited to 256 KiB.' }
    try { $document = ConvertFrom-Json -InputObject (Get-Content -LiteralPath $Path -Raw -Encoding UTF8 -ErrorAction Stop) -ErrorAction Stop }
    catch { throw ('Command definition is not valid JSON: ' + $Path) }
    return ConvertTo-FlintCommandDefinition $document $Source
}

function Get-FlintCoreCommandDirectory {
    return Join-Path (Split-Path $PSScriptRoot -Parent) 'tools\commands'
}

function Get-FlintCommands {
    param([string]$CoreDirectory, $Plugins)
    # Flint can define programs in tools\commands. A plugin that defines the same program replaces that definition
    # whole; plugins that define the same program share it, each adding its rules. The first of them to describe the
    # program describes it: the description says what the program is, and each plugin's guide says how it uses it.
    $commands = @{}
    if ($CoreDirectory -and (Test-Path -LiteralPath $CoreDirectory -PathType Container)) {
        foreach ($file in @(Get-ChildItem -LiteralPath $CoreDirectory -Filter '*.json' -File -ErrorAction Stop | Sort-Object Name)) {
            $definition = Read-FlintCommandDefinitionFile $file.FullName 'core'
            if ($commands.ContainsKey($definition.executor)) { throw ('Flint defines ' + $definition.executor + ' twice in ' + $CoreDirectory + '.') }
            $commands[$definition.executor] = New-FlintCommand $definition
        }
    }
    foreach ($plugin in @($Plugins | Where-Object { $_ })) {
        foreach ($definition in @($plugin.commands)) {
            $command = $commands[$definition.executor]
            if (-not $command -or @($command.sources) -ccontains 'core') { $commands[$definition.executor] = New-FlintCommand $definition; continue }
            $command.rules += @($definition.rules)
            if (-not $command.description) { $command.description = $definition.description }
            foreach ($name in $definition.environment) { if ($command.environment -notcontains $name) { $command.environment += $name } }
            if ($definition.sign_in_prompt) { $command.sign_in_prompts += $definition.sign_in_prompt }
            $command.sources += $definition.source
        }
    }
    return $commands
}

function New-FlintCommand {
    param($Definition)
    $prompts = @()
    if ($Definition.sign_in_prompt) { $prompts = @($Definition.sign_in_prompt) }
    return @{
        executor = $Definition.executor; description = [string]$Definition.description; environment = @($Definition.environment); sign_in_prompts = $prompts
        rules = @($Definition.rules); sources = @($Definition.source)
    }
}

function Get-FlintSignInPrompts {
    param([hashtable]$Session, [string]$Executor)
    # The expressions stay separate: joined into one, their groups and backreferences would be renumbered.
    $command = $Session.Commands[$Executor]
    if (-not $command) { return }
    # Callers collect the prompts with @(), which keeps one prompt or none an array.
    return @($command.sign_in_prompts)
}

function Test-FlintCommandRule {
    param($Rule, [string[]]$Arguments)
    # Match the actual leading command path before interpreting any option values.
    if ($Arguments.Count -lt $Rule.command.Count) { return $false }
    for ($i = 0; $i -lt $Rule.command.Count; $i++) { if ($Arguments[$i] -cne $Rule.command[$i]) { return $false } }
    $words = @(); $seen = @{}
    for ($i = $Rule.command.Count; $i -lt $Arguments.Count; $i++) {
        $token = $Arguments[$i]
        if ($token.StartsWith('-')) {
            $split = $token -split '=', 2
            $name = $split[0]
            if ($name -cnotin $Rule.options.PSObject.Properties.Name -or $seen.ContainsKey($name)) { return $false }
            $option = $Rule.options.$name
            $seen[$name] = $true
            if ($option.switch) {
                if ($split.Count -ne 1) { return $false }
                continue
            }
            if ($split.Count -eq 2) { $value = $split[1] }
            else { $i++; if ($i -ge $Arguments.Count) { return $false }; $value = $Arguments[$i] }
            if ($value.StartsWith('-')) { return $false }
            if ($null -ne $option.values -and $value -cnotin $option.values) { return $false }
            if ($option.pattern -and $value -cnotmatch $option.pattern) { return $false }
        } else { $words += $token }
    }
    foreach ($property in $Rule.options.PSObject.Properties) { if ($property.Value.required -and -not $seen.ContainsKey($property.Name)) { return $false } }
    $extra = $words.Count
    if ($extra -gt 0) {
        if (-not $Rule.positionals -or $extra -gt $Rule.positionals.max) { return $false }
        foreach ($word in $words) { if ($word -cnotmatch $Rule.positionals.pattern) { return $false } }
    }
    return $true
}

function Get-FlintReadOnlyRuleSource {
    param([hashtable]$Session, $Invocation)
    # Rules are validated once at session start; the source names Flint or the plugin whose rule matched.
    $command = $Session.Commands[[string]$Invocation.executor]
    if (-not $command) { return $null }
    foreach ($entry in @($command.rules)) {
        if ($entry -and (Test-FlintCommandRule $entry.rule @($Invocation.arguments))) { return $entry.source }
    }
    return $null
}

function Read-FlintYesNo {
    param([hashtable]$Session)
    # A stray Enter must not decide, so the question repeats until the answer is y or n.
    while ($true) {
        try { $answer = Read-Host 'y/n' } catch { return $null }
        if ($null -eq $answer) { return $null }
        $choice = $answer.Trim().ToLowerInvariant()
        if ($choice -ceq 'y' -or $choice -ceq 'n') {
            # Any n, to an approval or to a sign-in, ends the turn: the user is at the terminal and says next what to do.
            if ($choice -ceq 'n' -and $Session) { $Session.Declined = $true }
            return $choice
        }
        # Any other answer is erased with the prompt line, so the question appears once. Moving the cursor needs ANSI,
        # because ConstrainedLanguage cannot set RawUI.CursorPosition; otherwise the prompt repeats on the next line.
        if ($Session.Ui.Live -and $Session.Ui.Ansi) {
            # The prompt "y/n: " and a long answer can wrap onto more rows. A wide character that does not fit at the
            # end of a row moves to the next one, so rows are counted character by character.
            $rows = 1; $column = 5; $width = Get-FlintTerminalWidth
            foreach ($unit in @(Get-FlintDisplayUnits $answer)) {
                if ($column + $unit.Width -gt $width) { $rows++; $column = 0 }
                $column += $unit.Width
            }
            Write-Host ([string][char]27 + '[' + $rows + 'A' + [char]27 + '[0J' + "`r") -NoNewline
        }
    }
}

function Read-FlintDirectoryApproval {
    param([hashtable]$Session, [string]$Directory, [string]$Target, [string]$Operation)
    Initialize-FlintUi $Session
    if (-not $Session.Ui.Live) { return $null }
    Clear-FlintProgress $Session
    Write-Host ''
    Write-Host (Protect-FlintText $Session ('Operation: ' + $Operation + ' ' + $Target)) -ForegroundColor Yellow
    Write-Host (Protect-FlintText $Session ('Allow writes in this directory and its descendants for this session: ' + $Directory)) -ForegroundColor Yellow
    return Read-FlintYesNo $Session
}

function Resolve-FlintFilePermission {
    param([hashtable]$Session, [string]$Name, $ToolArguments, [string]$CallId)
    $target = Resolve-FlintFileTarget $Session.Root $Name $ToolArguments $Session.ProtectedPaths
    if (Test-FlintPathWithinDirectory $target $Session.Root) {
        return @{ allowed = $true; read_only = $false; directory = $Session.Root }
    }
    foreach ($directory in @($Session.Approvals.files)) {
        if (Test-FlintPathWithinDirectory $target $directory) {
            Write-FlintEvent $Session 'directory_permission' @{ call_id = $CallId; directory = $directory; target = $target }
            return @{ allowed = $true; read_only = $false; directory = $directory }
        }
    }
    $directory = Split-Path $target -Parent
    if ($Name -ceq 'create_directory') { $directory = $target }
    Write-FlintEvent $Session 'directory_approval_requested' @{ call_id = $CallId; directory = $directory; target = $target; operation = $Name }
    $answer = Read-FlintDirectoryApproval $Session $directory $target $Name
    $allowed = $null -ne $answer -and $answer.Trim() -ceq 'y'
    Write-FlintEvent $Session 'directory_approval_decided' @{ call_id = $CallId; directory = $directory; allowed = $allowed }
    if ($allowed) { $Session.Approvals.files = @($Session.Approvals.files) + $directory }
    $status = 'denied'
    if ($null -eq $answer) { $status = 'approval_required' }
    return @{ allowed = $allowed; read_only = $false; directory = $directory; status = $status }
}

function Read-FlintCommandApproval {
    param([hashtable]$Session, $Invocation, [string]$Purpose)
    Initialize-FlintUi $Session
    if (-not $Session.Ui.Live) { return $null }
    Clear-FlintProgress $Session
    Write-Host ''
    Write-Host (Protect-FlintText $Session ('Purpose (model-provided): ' + $Purpose)) -ForegroundColor Yellow
    # Arguments are redacted one by one, JSON by its structure, before they are laid out for display; the invocation
    # and its approval signature keep the arguments as written. JSON unchanged by redaction keeps its own text.
    $shownArguments = Protect-FlintValue $Session @($Invocation.arguments) -Untrusted
    foreach ($line in @(Get-FlintApprovalCommandLines $Invocation.executor $shownArguments)) {
        Write-Host (Protect-FlintText $Session $line) -ForegroundColor Yellow
    }
    # The working directory and executable path still belong to the approved invocation and the trajectory.
    foreach ($name in $Invocation.environment.Keys) {
        if ($Invocation.environment[$name]) { Write-Host (Protect-FlintText $Session ($name + ': ' + $Invocation.environment[$name])) }
    }
    Write-Host 'This command is not on the read-only list and may make changes. Allow this exact invocation for this session?' -ForegroundColor Yellow
    return Read-FlintYesNo $Session
}

function Read-FlintSignInApproval {
    param([hashtable]$Session, [string]$Executor, [string[]]$Arguments)
    Initialize-FlintUi $Session
    if (-not $Session.Ui.Live) { return $null }
    Clear-FlintProgress $Session
    Write-Host ''
    Write-Host ($Executor + ' needs you to sign in: it asked for an interactive sign-in.') -ForegroundColor Yellow
    Write-Host (Protect-FlintText $Session ('Flint can run this read here, and ' + $Executor + ' shows how to sign in: ' + (@($Executor) + $Arguments -join ' '))) -ForegroundColor Yellow
    Write-Host ('Sign in now? ' + $Executor + ' keeps the sign-in until it expires.') -ForegroundColor Yellow
    return Read-FlintYesNo $Session
}

function Resolve-FlintCommandPermission {
    param([hashtable]$Session, $Invocation, [string]$CallId, [string]$Purpose)
    $ruleSource = Get-FlintReadOnlyRuleSource $Session $Invocation
    if ($ruleSource) {
        Write-FlintEvent $Session 'command_permission' @{ call_id = $CallId; source = 'fixed_read'; rule_source = $ruleSource; invocation = $Invocation }
        return @{ allowed = $true; read_only = $true; source = 'fixed_read'; rule_source = $ruleSource }
    }
    return Resolve-FlintSessionApproval $Session $Invocation $CallId $Purpose command Read-FlintCommandApproval
}

function Resolve-FlintSessionApproval {
    param([hashtable]$Session, $Invocation, [string]$CallId, [string]$Purpose, [string]$Kind, [string]$Prompt)
    # An approval covers one exact invocation and lasts only as long as this Flint process.
    $signature = ConvertTo-Json -InputObject $Invocation -Depth 16 -Compress
    if (@($Session.Approvals[$Invocation.executor]) -ccontains $signature) {
        Write-FlintEvent $Session ($Kind + '_permission') @{ call_id = $CallId; source = 'session_exact'; invocation = $Invocation }
        return @{ allowed = $true; read_only = $false; source = 'session_exact' }
    }
    Write-FlintEvent $Session ($Kind + '_approval_requested') @{ call_id = $CallId; invocation = $Invocation; purpose = $Purpose }
    $answer = & $Prompt $Session $Invocation -Purpose $Purpose
    $allowed = $null -ne $answer -and $answer.Trim() -ceq 'y'
    Write-FlintEvent $Session ($Kind + '_approval_decided') @{ call_id = $CallId; allowed = $allowed }
    if ($allowed) { $Session.Approvals[$Invocation.executor] = @($Session.Approvals[$Invocation.executor]) + $signature }
    $status = 'denied'
    if ($null -eq $answer) { $status = 'approval_required' }
    return @{ allowed = $allowed; read_only = $false; source = 'user'; status = $status }
}
