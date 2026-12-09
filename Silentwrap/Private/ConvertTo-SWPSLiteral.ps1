function ConvertTo-SWPSLiteral {
    <#
    .SYNOPSIS
    Turns any text into a safe single-quoted PowerShell string literal.

    .DESCRIPTION
    Values read from an installer (product name, publisher, file name) are
    untrusted. Before they are written into a generated script they pass
    through here:

    - Control characters and line or paragraph separators are removed, so a
      value can never start a new line of code.
    - Every single quote is doubled. PowerShell also treats the typographic
      quotes U+2018, U+2019, U+201A and U+201B as single quotes, so those are
      doubled too.

    The result is always one string constant, never code.

    .PARAMETER Value
    The text to quote. $null becomes an empty string.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Value
    )

    if ($null -eq $Value) {
        $Value = ''
    }
    $clean = [regex]::Replace($Value, '[\p{Cc}\p{Zl}\p{Zp}]', '')
    $quotes = "'" + [char]0x2018 + [char]0x2019 + [char]0x201A + [char]0x201B
    $escaped = [regex]::Replace($clean, "[$quotes]", '$0$0')
    return "'" + $escaped + "'"
}

function ConvertTo-SWCommentText {
    <#
    .SYNOPSIS
    Makes untrusted text safe to place after ## in a generated script.

    .DESCRIPTION
    Removes control characters and line separators, so the text cannot end
    the comment, and shortens it to MaxLength characters.

    .PARAMETER Value
    The text to clean.

    .PARAMETER MaxLength
    The longest text to keep.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Value,

        [ValidateRange(1, 1000)]
        [int]$MaxLength = 200
    )

    if ($null -eq $Value) {
        return ''
    }
    $clean = [regex]::Replace($Value, '[\p{Cc}\p{Zl}\p{Zp}]', ' ').Trim()
    if ($clean.Length -gt $MaxLength) {
        $clean = $clean.Substring(0, $MaxLength)
    }
    return $clean
}
