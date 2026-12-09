function Get-FlintResultDirectory {
    param([string]$Root, [string]$SessionId)
    if ($SessionId -cnotmatch '^[a-f0-9]{32}$') { throw 'Invalid result session ID.' }
    return Join-Path (Join-Path $Root '.flint\results') $SessionId
}

function Assert-FlintResultPath {
    param([string]$Path)
    if ($Path -notmatch '^[A-Za-z]:[\\/]' -or $Path.Length -gt 240) { throw 'Result files require a local absolute path of at most 240 characters.' }
    Assert-FlintNoLinkInPath $Path 'Result files cannot use symlinks or junctions.'
}

function Assert-FlintResultJsonDepth {
    param($Value, [int]$Depth = 0)
    # Only arrays and objects add depth, so other values are skipped without a call.
    if ($Value -is [array]) {
        if ($Depth -gt 100) { throw 'Response JSON exceeds the supported depth of 100.' }
        foreach ($item in $Value) { if ($item -is [array] -or $item -is [pscustomobject]) { Assert-FlintResultJsonDepth $item ($Depth + 1) } }
    } elseif ($Value -is [pscustomobject]) {
        if ($Depth -gt 100) { throw 'Response JSON exceeds the supported depth of 100.' }
        foreach ($property in $Value.PSObject.Properties) {
            $child = $property.Value
            if ($child -is [array] -or $child -is [pscustomobject]) { Assert-FlintResultJsonDepth $child ($Depth + 1) }
        }
    }
}

function Format-FlintJsonIndent {
    param([string]$Json)
    # Saved JSON is indented by 2 spaces per level. kubectl indents by 4, and Windows PowerShell indents a nested value to
    # the column of its key, which nearly doubled a redacted 370 KB result. In both, each line holds one member or one
    # bracket, and strings never span lines, so only the spaces before a line, and the second space PowerShell writes
    # after a key, change. JSON on one line stays as it is.
    $Json = $Json -replace '(?m)^([ ]*"(?:[^"\\\r\n]|\\.)*"):  ', '$1: '
    $pads = @('')
    $depth = 0
    $lines = foreach ($line in ($Json -split '\r?\n')) {
        $content = $line.TrimStart()
        if ($content.Length -eq 0) { continue }
        if (($content[0] -eq ']' -or $content[0] -eq '}') -and $depth -gt 0) { $depth-- }
        while ($pads.Count -le $depth) { $pads += $pads[-1] + '  ' }
        $pads[$depth] + $content
        $last = $content[$content.Length - 1]
        if ($last -eq '[' -or $last -eq '{') { $depth++ }
    }
    return $lines -join "`n"
}

function Get-FlintResultPreview {
    param([AllowEmptyString()][string]$Text)
    # A result of up to 16384 characters goes to the model whole: reading it back later costs another
    # model call, which outweighs the context it takes. Longer results return this much as a preview.
    if ($Text.Length -le 16384) { return $Text }
    $length = 16384
    # Never end the preview on the first half of a surrogate pair.
    $last = [int][char]$Text[$length - 1]
    if ($last -ge 55296 -and $last -le 56319) { $length-- }
    return $Text.Substring(0, $length)
}

function Save-FlintResult {
    param([hashtable]$Session, [AllowEmptyString()][string]$Content, [switch]$CommandOutput)
    $directory = Get-FlintResultDirectory $Session.Root $Session.Id
    $id = [guid]::NewGuid().ToString('N')
    $format = 'text'; $extension = '.txt'; $decoded = $null; $itemCount = $null; $nextLink = $null
    if ($Content.TrimStart() -match '^[\[{]') {
        # Invalid JSON can still be a useful HTTP error body; preserve it as redacted text.
        try {
            # An object wrapper preserves empty and single-item root arrays in PowerShell 5.1.
            $decoded = (ConvertFrom-Json -InputObject ('{"response":' + $Content + '}') -ErrorAction Stop).response
            $format = 'json'; $extension = '.json'
        } catch { }
    }
    if ($format -eq 'json') {
        Assert-FlintResultJsonDepth $decoded
        $safe = Protect-FlintValue $Session $decoded -Untrusted
        $text = ConvertTo-Json -InputObject $safe -Depth 100
        # Programs such as kubectl print indented JSON. When redaction changes nothing, the program's own text is saved
        # line for line, so values keep its spelling and line numbers match what it printed. Text with duplicate keys
        # is never reused.
        if ($CommandOutput) {
            $decodedJson = ConvertTo-Json -InputObject $decoded -Depth 100 -Compress
            if ((ConvertTo-Json -InputObject $safe -Depth 100 -Compress) -ceq $decodedJson -and (Test-FlintJsonKeysKept $Content $decodedJson)) { $text = $Content }
        }
        $text = Format-FlintJsonIndent $text
        if ($safe -is [array]) { $itemCount = $safe.Count }
        elseif ($safe.value -is [array]) { $itemCount = $safe.value.Count }
        if ($safe -isnot [array] -and $safe.nextLink -is [string] -and $safe.nextLink.Length -le 8192) { $nextLink = $safe.nextLink }
    } else { $text = Protect-FlintText $Session $Content }
    $path = Join-Path $directory ($id + $extension)
    $temporary = Join-Path $directory ($id + '.tmp')
    Assert-FlintResultPath $path
    Assert-FlintResultPath $temporary
    New-Item -ItemType Directory -Path $directory -Force -ErrorAction Stop | Out-Null
    try {
        Set-Content -LiteralPath $temporary -Value $text -Encoding UTF8 -NoNewline -ErrorAction Stop
        Assert-FlintResultPath $path
        Move-Item -LiteralPath $temporary -Destination $path -ErrorAction Stop
    } finally { Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue }
    $preview = Get-FlintResultPreview $text
    $result = @{
        result_id = $id; result_path = $path; format = $format
        size_bytes = (Get-Item -LiteralPath $path -ErrorAction Stop).Length; content_chars = $text.Length
        item_count = $itemCount; next_link = $nextLink
        output = $preview; preview_truncated = ($preview.Length -lt $text.Length)
    }
    # A list in the Kubernetes form keeps its entries under items and the next page's token under metadata.continue.
    if ($CommandOutput -and $format -eq 'json' -and $safe -isnot [array]) {
        if ($safe.items -is [array]) { $result.item_count = $safe.items.Count }
        $result.next_continue = $null
        if ($safe.metadata.continue -is [string]) { $result.next_continue = $safe.metadata.continue }
    }
    return $result
}
