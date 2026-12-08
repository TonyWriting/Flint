#Requires -Version 5.1
. (Join-Path (Split-Path $PSScriptRoot -Parent) 'TestSupport.ps1')
$script:Cases = 0
function New-PluginCase {
    param([hashtable]$Manifest = @{}, [object[]]$Rules)
    $script:Cases++
    return New-TestPlugin (Join-Path $TestRoot ('case-' + $script:Cases)) -Manifest $Manifest -Rules $Rules
}
try {
    $valid = New-PluginCase
    $plugin = Test-FlintPlugin $valid
    Assert-True ($plugin.name -ceq 'example' -and $plugin.version -ceq '1.0.0' -and $plugin.file_count -eq 5) 'Accept a complete data-only plugin.'
    Assert-True (@($plugin.commands).Count -eq 1 -and $plugin.commands[0].executor -ceq 'kubectl' -and @($plugin.commands[0].rules).Count -eq 2 -and
        $plugin.commands[0].rules[0].source -ceq 'plugin:example') 'Read the programs a plugin defines, with rules tagged by their source.'
    Assert-True ((Test-Path -LiteralPath $plugin.guide -PathType Leaf) -and $plugin.guide.EndsWith('\guide.md')) 'Resolve the guide to a file inside the plugin.'
    $minimal = New-PluginCase -Manifest @{ commands = $null }
    $plugin = Test-FlintPlugin $minimal
    Assert-True (@($plugin.commands).Count -eq 0) 'A knowledge-only plugin needs only a manifest and a guide.'
    Assert-True (@((Read-FlintCommandDefinitionFile (Join-Path $RepoRoot 'tests\fixtures\commands\kubectl.json') core).rules).Count -gt 0) 'Read a definition in the format Flint uses for its own programs.'

    Assert-Throws { Test-FlintPlugin (Join-Path $TestRoot 'missing') } '*Plugin directory not found*'
    $empty = Join-Path $TestRoot 'empty'
    New-Item -ItemType Directory -Path $empty | Out-Null
    Assert-Throws { Test-FlintPlugin $empty } '*No plugin.json*'
    Assert-Throws { Test-FlintPlugin (New-PluginCase -Manifest @{ schema_version = 2 }) } '*Unsupported plugin schema_version*'
    foreach ($case in @(
        @{ manifest = @{ extra = 'x' }; pattern = "*unknown field 'extra'*" },
        @{ manifest = @{ name = 'Bad_Name' }; pattern = '*name must be*' },
        @{ manifest = @{ version = '1.0' }; pattern = '*MAJOR.MINOR.PATCH*' },
        @{ manifest = @{ summary = '' }; pattern = '*summary must be*' },
        @{ manifest = @{ guide = 'missing.md' }; pattern = '*guide refers to*' },
        @{ manifest = @{ guide = '../outside.md' }; pattern = "*without '.' or '..'*" },
        @{ manifest = @{ guide = 'C:/guide.md' }; pattern = "*relative path inside the plugin*" },
        @{ manifest = @{ guide = 'docs/index.txt' }; pattern = '*must name a .md file*' },
        @{ manifest = @{ docs_index = 'docs/index.md' }; pattern = "*unknown field 'docs_index'*" },
        @{ manifest = @{ kubectl = @{ rules = 'permissions/kubectl.json' } }; pattern = "*unknown field 'kubectl'*" },
        @{ manifest = @{ commands = 'permissions/kubectl.json' }; pattern = '*commands must be an array*' },
        @{ manifest = @{ commands = @() }; pattern = '*commands must be an array of 1 to 16*' },
        @{ manifest = @{ commands = @('permissions/missing.json') }; pattern = '*commands permissions/missing.json*not a valid file*' },
        @{ manifest = @{ commands = @('permissions/kubectl.json', 'permissions/kubectl.json') }; pattern = '*defines kubectl again*' }
    )) { Assert-Throws { Test-FlintPlugin (New-PluginCase -Manifest $case.manifest) } $case.pattern }

    # A definition is checked for its structure only; which calls are read-only is the plugin's decision.
    $any = New-TestRule @('delete', 'secrets')
    $any.options['--raw'] = [ordered]@{ pattern = '^/.*$' }
    Assert-True (@((Test-FlintPlugin (New-PluginCase -Rules @($any))).commands[0].rules).Count -eq 1) 'Accept any rule with a valid structure.'
    function New-DefinitionCase {
        param([string]$Json)
        $path = New-PluginCase
        Set-Content -LiteralPath (Join-Path $path 'permissions\kubectl.json') -Value $Json -Encoding UTF8
        return $path
    }
    $environment = Test-FlintPlugin (New-DefinitionCase '{"version":1,"executor":"kubectl","environment":["KUBECONFIG"],"sign_in_prompt":"(?i)enter the code","rules":[]}')
    $optionsOnly = Test-FlintPlugin (New-DefinitionCase '{"version":1,"executor":"tool","rules":[{"command":[],"read_only":true,"options":{"--version":{"required":true,"switch":true}}}]}')
    Assert-True (@($optionsOnly.commands[0].rules).Count -eq 1) 'Accept a rule for calls made of options only.'
    $described = Test-FlintPlugin (New-DefinitionCase '{"version":1,"executor":"kubectl","description":"Kubernetes command-line tool.","rules":[]}')
    Assert-True ($described.commands[0].description -ceq 'Kubernetes command-line tool.' -and $environment.commands[0].description -ceq '') 'Read the description of a program.'
    Assert-True ((@($environment.commands[0].environment) -join ',') -ceq 'KUBECONFIG' -and $environment.commands[0].sign_in_prompt -ceq '(?i)enter the code' -and @($environment.commands[0].rules).Count -eq 0) 'Read the variables and the sign-in prompt of a program.'
    foreach ($case in @(
        @{ json = '{"version":1,"executor":"kubectl","rules":[],"extra":1}'; pattern = '*can add description, environment and sign_in_prompt*' },
        @{ json = '{"version":2,"executor":"kubectl","rules":[]}'; pattern = '*needs version 1*' },
        @{ json = '{"version":1,"executor":"kubectl"}'; pattern = '*needs version 1, executor and rules*' },
        @{ json = '{"version":1,"executor":"kube ctl","rules":[]}'; pattern = '*executor must be a program name*' },
        @{ json = '{"version":1,"executor":"azure","rules":[]}'; pattern = '*other than azure and files*' },
        @{ json = '{"version":1,"executor":"kubectl","description":"","rules":[]}'; pattern = '*description must be a single line*' },
        @{ json = '{"version":1,"executor":"kubectl","description":"Kubernetes\ncommand-line tool.","rules":[]}'; pattern = '*description must be a single line*' },
        @{ json = ('{"version":1,"executor":"kubectl","description":"' + ('x' * 201) + '","rules":[]}'); pattern = '*description must be a single line of 1 to 200*' },
        @{ json = '{"version":1,"executor":"kubectl","description":["Kubernetes"],"rules":[]}'; pattern = '*description must be a single line*' },
        @{ json = '{"version":1,"executor":"kubectl","environment":["KUBE-CONFIG"],"rules":[]}'; pattern = '*invalid variable name*' },
        @{ json = '{"version":1,"executor":"kubectl","environment":["KUBECONFIG","kubeconfig"],"rules":[]}'; pattern = "*repeats 'kubeconfig'*" },
        @{ json = '{"version":1,"executor":"aws","environment":["AWS_SECRET_ACCESS_KEY"],"rules":[]}'; pattern = "*'AWS_SECRET_ACCESS_KEY' looks like a credential*" },
        @{ json = '{"version":1,"executor":"gh","environment":["GITHUB_TOKEN"],"rules":[]}'; pattern = "*'GITHUB_TOKEN' looks like a credential*" },
        @{ json = '{"version":1,"executor":"tool","rules":[{"command":[],"read_only":true,"options":{}}]}'; pattern = '*at least one argument*' },
        @{ json = '{"version":1,"executor":"kubectl","sign_in_prompt":"(unclosed","rules":[]}'; pattern = '*not a valid regular expression*' },
        @{ json = '{"version":1,"executor":"kubectl","rules":[{"command":["get"],"read_only":true,"options":{"--output":{"pattern":"json"}}}]}'; pattern = '*anchored*' },
        @{ json = 'not json'; pattern = '*not valid JSON*' }
    )) { Assert-Throws { Test-FlintPlugin (New-DefinitionCase $case.json) } ('*commands permissions/kubectl.json*' + $case.pattern) }
    $writeRule = New-TestRule @('get', 'widgets.example.io')
    $writeRule.read_only = $false
    Assert-Throws { Test-FlintPlugin (New-PluginCase -Rules @($writeRule)) } '*read-only*'

    $script = New-PluginCase
    Set-Content -LiteralPath (Join-Path $script 'tool.ps1') -Value 'Write-Host hi' -Encoding UTF8
    Assert-Throws { Test-FlintPlugin $script } '*tool.ps1: only .md, .json and .txt files are allowed*'
    $hidden = New-PluginCase
    Set-Content -LiteralPath (Join-Path $hidden '.env') -Value 'TOKEN=1' -Encoding UTF8
    Assert-Throws { Test-FlintPlugin $hidden } '*.env*protected*'
    $large = New-PluginCase
    Set-Content -LiteralPath (Join-Path $large 'docs\large.md') -Value ('x' * 1048577) -Encoding ASCII -NoNewline
    Assert-Throws { Test-FlintPlugin $large } '*large.md: files are limited to 1 MiB*'
    $deep = New-PluginCase
    $deepDirectory = Join-Path $deep ('docs\' + ('d' * 116))
    New-Item -ItemType Directory -Path $deepDirectory | Out-Null
    Assert-Throws { Test-FlintPlugin $deep } '*relative paths are limited to 120 characters*'
    $linked = New-PluginCase
    $outside = Join-Path $TestRoot 'outside'
    New-Item -ItemType Directory -Path $outside | Out-Null
    $null = & cmd.exe /d /c mklink /J (Join-Path $linked 'docs\linked') $outside
    Assert-True ($LASTEXITCODE -eq 0) 'Create a junction fixture.'
    Assert-Throws { Test-FlintPlugin $linked } '*linked: symlinks and junctions are not allowed*'
    $null = & cmd.exe /d /c rmdir (Join-Path $linked 'docs\linked')
    $several = New-PluginCase -Manifest @{ version = 'x'; extra = 1 }
    $message = ''
    try { $null = Test-FlintPlugin $several } catch { $message = $_.Exception.Message }
    Assert-True ($message -like '*unknown field*' -and $message -like '*MAJOR.MINOR.PATCH*') 'Report every validation error at once.'
    Write-Host 'All plugin validation tests passed.'
} finally { Remove-TestFixture }
