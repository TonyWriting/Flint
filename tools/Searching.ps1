function Add-FlintSearchMatch {
    param([hashtable]$State, [AllowEmptyString()][string]$Line, [int]$Index)
    # The match is on line $State.line, at $Index.
    if ($State.matches.Count -ge $State.max_matches) {
        $State.truncated = $true; $State.next_line = $State.line
        return $true
    }
    $start = $Index - 80
    if ($start -lt 0) { $start = 0 }
    if ($start -gt 0 -and [int][char]$Line[$start] -ge 56320 -and [int][char]$Line[$start] -le 57343) { $start-- }
    $take = $Line.Length - $start
    if ($take -gt 512) {
        $take = 512
        $last = [int][char]$Line[$start + $take - 1]
        if ($last -ge 55296 -and $last -le 56319) { $take-- }
    }
    $match = Protect-FlintValue $null @{
        line = $State.line; column = $Index + 1; text = $Line.Substring($start, $take)
        text_start_column = $start + 1; text_truncated = ($start -gt 0 -or $start + $take -lt $Line.Length)
    }
    $length = (ConvertTo-Json $match -Depth 8 -Compress).Length + 1
    if ($State.characters + $length -gt 30000) {
        $State.truncated = $true; $State.next_line = $State.line
        return $true
    }
    $State.matches += $match; $State.characters += $length
    return $false
}

function Search-FlintText {
    param([string]$Root, [string]$SessionId, $ToolArguments, [string[]]$ProtectedPaths)
    $path = Resolve-FlintFileTarget $Root read_file $ToolArguments $ProtectedPaths -SessionId $SessionId
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw 'File does not exist or is a directory.' }
    $state = @{
        line = 0; start_line = $ToolArguments.start_line; keyword = $ToolArguments.keyword
        max_matches = $ToolArguments.max_matches; matches = @(); characters = 0; truncated = $false; next_line = $null
    }
    # Stream to the next page boundary, including long files and saved HTTP results. Lines arrive in blocks, and only
    # a matching line reaches a function call: with a pipeline step and a call for each line, a 4,300-line saved
    # result took about 0.5 s to search, and it takes about 0.1 s here.
    Get-Content -LiteralPath $path -Encoding UTF8 -ReadCount 1000 -ErrorAction Stop |
        ForEach-Object {
            $block = @($_)
            if (($block -join "`n").Contains([string][char]0)) { throw 'Binary files are not supported.' }
            # Locals keep the loop off hashtable lookups; the state takes the line number of each match.
            $number = $state.line; $startLine = $state.start_line; $keyword = $state.keyword; $full = $false
            foreach ($text in $block) {
                $number++
                if ($number -lt $startLine) { continue }
                $index = ([string]$text).IndexOf($keyword, [StringComparison]::OrdinalIgnoreCase)
                if ($index -lt 0) { continue }
                $state.line = $number
                if (Add-FlintSearchMatch $state ([string]$text) $index) { $full = $true; break }
            }
            $state.line = $number
            if ($full) { $true }
        } |
        Select-Object -First 1 | Out-Null
    return @{
        status = 'ok'; exit_code = 0; retryable = $false; duration_ms = 0
        output = ('Found {0} matching line(s) on this page.' -f $state.matches.Count)
        matches = $state.matches; matches_returned = $state.matches.Count
        truncated = $state.truncated; next_line = $state.next_line; start_line = $ToolArguments.start_line
    }
}
