function ConvertFrom-SWWingetYaml {
    <#
    .SYNOPSIS
    Reads a winget manifest (YAML) into hashtables and arrays.

    .DESCRIPTION
    Windows PowerShell has no YAML reader, and Silentwrap installs no extra
    modules, so this reads the part of YAML that winget manifests use:
    mappings and lists nested by indentation, lists of mappings
    ("- Key: value"), plain, 'single' and "double" quoted scalars, comments,
    and | or > block text. Every value is returned as a string; flow
    collections ([a, b]) are returned as their text.

    It is not a general YAML reader. It is only used on manifests from the
    winget-pkgs repository, which are validated against winget's schema
    before they are merged.

    .PARAMETER Yaml
    The manifest text.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Yaml
    )

    $lines = New-Object -TypeName System.Collections.Generic.List[object]
    foreach ($raw in ($Yaml -split "`r?`n")) {
        $text = $raw.TrimEnd()
        $trimmed = $text.TrimStart()
        if ($trimmed -eq '' -or $trimmed.StartsWith('#') -or $trimmed -eq '---' -or $trimmed -eq '...') {
            # Blank lines still matter inside block text.
            $lines.Add([pscustomobject]@{ Indent = -1; Text = ''; Raw = $text })
            continue
        }
        $lines.Add([pscustomobject]@{ Indent = $text.Length - $trimmed.Length; Text = $trimmed; Raw = $text })
    }

    $state = @{ Index = 0; Lines = $lines }
    $result = ConvertFrom-SWYamlBlock -State $state -Indent 0
    if ($result -isnot [hashtable]) {
        return @{}
    }
    return $result
}

function ConvertFrom-SWYamlScalar {
    <#
    .SYNOPSIS
    Turns a YAML scalar's text into a string: removes quotes and a trailing comment.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyString()]
        [string]$Text
    )

    $value = $Text.Trim()
    if ($value.StartsWith("'")) {
        $end = $value.Length - 1
        while ($end -gt 0 -and $value[$end] -ne "'") {
            $end--
        }
        if ($end -gt 0) {
            return $value.Substring(1, $end - 1).Replace("''", "'")
        }
        return $value.Substring(1)
    }
    if ($value.StartsWith('"')) {
        $builder = New-Object -TypeName System.Text.StringBuilder
        $i = 1
        while ($i -lt $value.Length) {
            $character = $value[$i]
            if ($character -eq '\' -and $i + 1 -lt $value.Length) {
                $next = $value[$i + 1]
                switch -CaseSensitive ($next) {
                    'n' { [void]$builder.Append("`n") }
                    't' { [void]$builder.Append("`t") }
                    'r' { [void]$builder.Append("`r") }
                    default { [void]$builder.Append($next) }
                }
                $i += 2
                continue
            }
            if ($character -eq '"') {
                break
            }
            [void]$builder.Append($character)
            $i++
        }
        return $builder.ToString()
    }
    # A comment starts with " #" in a plain scalar.
    $comment = $value.IndexOf(' #')
    if ($comment -ge 0) {
        $value = $value.Substring(0, $comment).TrimEnd()
    }
    return $value
}

function Split-SWYamlKey {
    <#
    .SYNOPSIS
    Splits "Key: value" into the key and the value text, or returns $null when the text is not a mapping entry.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Text
    )

    if ($Text -match '^(?<key>"[^"]*"|''[^'']*''|[^\s#''"\-\[\{][^:]*?|-[^\s:][^:]*?)\s*:(?:\s+(?<value>.*))?$') {
        return @{
            Key   = ConvertFrom-SWYamlScalar -Text $Matches['key']
            Value = [string]$Matches['value']
        }
    }
    return $null
}

function Read-SWYamlBlockText {
    <#
    .SYNOPSIS
    Reads the lines of a | or > block scalar, which are indented more than its key.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [hashtable]$State,

        [Parameter(Mandatory)]
        [int]$ParentIndent,

        [string]$Style = '|'
    )

    $parts = New-Object -TypeName System.Collections.Generic.List[string]
    $blockIndent = -1
    while ($State.Index -lt $State.Lines.Count) {
        $line = $State.Lines[$State.Index]
        if ($line.Indent -ge 0 -and $line.Indent -le $ParentIndent) {
            break
        }
        if ($line.Indent -ge 0 -and $blockIndent -lt 0) {
            $blockIndent = $line.Indent
        }
        if ($line.Indent -lt 0) {
            $parts.Add('')
        }
        else {
            $parts.Add($line.Raw.Substring([System.Math]::Min($blockIndent, $line.Raw.Length)))
        }
        $State.Index++
    }
    while ($parts.Count -gt 0 -and $parts[$parts.Count - 1] -eq '') {
        $parts.RemoveAt($parts.Count - 1)
    }
    if ($Style.StartsWith('>')) {
        return ($parts -join ' ')
    }
    return ($parts -join "`n")
}

function ConvertFrom-SWYamlValue {
    <#
    .SYNOPSIS
    Reads the value after "Key:" or "- ": inline text, a block scalar, or a nested block on the next lines.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$State,

        [AllowEmptyString()]
        [string]$Text,

        [Parameter(Mandatory)]
        [int]$ParentIndent
    )

    $value = $Text.Trim()
    if ($value -match '^[|>][+-]?\d*$') {
        return Read-SWYamlBlockText -State $State -ParentIndent $ParentIndent -Style $value
    }
    if ($value -and -not $value.StartsWith('#')) {
        return ConvertFrom-SWYamlScalar -Text $value
    }
    # Nothing on the line: a nested block, or an empty value.
    $next = Get-SWYamlNextLine -State $State
    if ($null -eq $next) {
        return ''
    }
    # A list may sit at the same indent as its key ("Commands:" then "- vlc").
    $isListItem = $next.Text.StartsWith('- ') -or $next.Text -eq '-'
    if ($next.Indent -gt $ParentIndent -or ($next.Indent -eq $ParentIndent -and $isListItem)) {
        return ConvertFrom-SWYamlBlock -State $State -Indent $next.Indent
    }
    return ''
}

function Get-SWYamlNextLine {
    <#
    .SYNOPSIS
    Skips blank lines and returns the next line with content, without consuming it.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$State
    )

    while ($State.Index -lt $State.Lines.Count -and $State.Lines[$State.Index].Indent -lt 0) {
        $State.Index++
    }
    if ($State.Index -ge $State.Lines.Count) {
        return $null
    }
    return $State.Lines[$State.Index]
}

function ConvertFrom-SWYamlBlock {
    <#
    .SYNOPSIS
    Reads a mapping or a list whose lines start at the given indent.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$State,

        [Parameter(Mandatory)]
        [int]$Indent
    )

    $first = Get-SWYamlNextLine -State $State
    if ($null -eq $first) {
        return @{}
    }

    if ($first.Text.StartsWith('- ') -or $first.Text -eq '-') {
        $list = New-Object -TypeName System.Collections.Generic.List[object]
        while ($true) {
            $line = Get-SWYamlNextLine -State $State
            if ($null -eq $line -or $line.Indent -ne $Indent -or -not ($line.Text.StartsWith('- ') -or $line.Text -eq '-')) {
                break
            }
            $item = ''
            if ($line.Text.Length -gt 1) {
                $item = $line.Text.Substring(2)
            }
            $itemIndent = $Indent + 2
            $pair = $null
            if ($item) {
                $pair = Split-SWYamlKey -Text $item
            }
            if ($null -ne $pair) {
                # "- Key: value" starts a mapping; its other keys are indented to match Key.
                $itemIndent = $Indent + ($line.Text.Length - $item.Length)
                $State.Lines[$State.Index] = [pscustomobject]@{ Indent = $itemIndent; Text = $item; Raw = (' ' * $itemIndent) + $item }
                $list.Add((ConvertFrom-SWYamlBlock -State $State -Indent $itemIndent))
            }
            else {
                $State.Index++
                $list.Add((ConvertFrom-SWYamlValue -State $State -Text $item -ParentIndent $Indent))
            }
        }
        return , $list.ToArray()
    }

    $map = [ordered]@{}
    while ($true) {
        $line = Get-SWYamlNextLine -State $State
        if ($null -eq $line -or $line.Indent -ne $Indent) {
            break
        }
        if ($line.Text.StartsWith('- ') -or $line.Text -eq '-') {
            break
        }
        $pair = Split-SWYamlKey -Text $line.Text
        $State.Index++
        if ($null -eq $pair) {
            continue
        }
        $map[$pair.Key] = ConvertFrom-SWYamlValue -State $State -Text $pair.Value -ParentIndent $Indent
    }
    $table = @{}
    foreach ($key in $map.Keys) {
        $table[$key] = $map[$key]
    }
    return $table
}
