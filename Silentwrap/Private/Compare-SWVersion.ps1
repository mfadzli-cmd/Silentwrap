function ConvertTo-SWVersionPart {
    <#
    .SYNOPSIS
    Splits a version text into its numbers, for comparing versions that [version] can't read.

    .DESCRIPTION
    Apps write versions in many ways: '24.08', '3.0.21', '131.0.6778.86',
    '6.2.11 (50592)', 'v2.45.2.windows.1'. This keeps the numbers in order
    and drops the rest, so '6.2.11 (50592)' gives 6, 2, 11, 50592.
    Trailing zeros are removed, so '8.7' and '8.7.0.0' are equal.
    #>
    [CmdletBinding()]
    [OutputType([long[]])]
    param(
        [AllowEmptyString()]
        [AllowNull()]
        [string]$Version
    )

    $parts = New-Object -TypeName System.Collections.Generic.List[long]
    foreach ($match in [regex]::Matches([string]$Version, '\d+')) {
        $number = 0L
        if ([long]::TryParse($match.Value, [ref]$number)) {
            $parts.Add($number)
        }
        else {
            $parts.Add([long]::MaxValue)
        }
    }
    while ($parts.Count -gt 1 -and $parts[$parts.Count - 1] -eq 0) {
        $parts.RemoveAt($parts.Count - 1)
    }
    return , $parts.ToArray()
}

function Compare-SWVersion {
    <#
    .SYNOPSIS
    Compares two version texts: returns -1, 0 or 1, or $null when either has no numbers.

    .PARAMETER Version
    The version to compare, for example the installed one.

    .PARAMETER Other
    The version to compare it with, for example the latest one.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyString()]
        [AllowNull()]
        [string]$Version,

        [AllowEmptyString()]
        [AllowNull()]
        [string]$Other
    )

    $left = ConvertTo-SWVersionPart -Version $Version
    $right = ConvertTo-SWVersionPart -Version $Other
    if ($left.Count -eq 0 -or $right.Count -eq 0) {
        return $null
    }
    $count = [System.Math]::Max($left.Count, $right.Count)
    for ($i = 0; $i -lt $count; $i++) {
        $a = 0L
        $b = 0L
        if ($i -lt $left.Count) {
            $a = $left[$i]
        }
        if ($i -lt $right.Count) {
            $b = $right[$i]
        }
        if ($a -lt $b) {
            return -1
        }
        if ($a -gt $b) {
            return 1
        }
    }
    return 0
}
