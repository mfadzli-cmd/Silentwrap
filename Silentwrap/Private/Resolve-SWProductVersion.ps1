function Resolve-SWProductVersion {
    <#
    .SYNOPSIS
    Picks the product version of an executable from its version resource.

    .DESCRIPTION
    Uses the product version text. When that text is a plain version (such as
    '8.991') that differs from the version numbers in the same resource (such
    as 8.9.9.1), the numbers are used instead and a note says so. Text that is
    not a plain version, such as '4.1.8+af17af7', is kept as it is. Without
    product version text, the file version is used.

    .PARAMETER VersionInfo
    The output of Get-SWVersionInfo.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        [pscustomobject]$VersionInfo
    )

    $version = $null
    $note = $null
    if ($null -ne $VersionInfo) {
        $text = Get-SWPropertyValue -InputObject $VersionInfo -Name 'ProductVersion'
        $number = Get-SWPropertyValue -InputObject $VersionInfo -Name 'ProductVersionNumber'
        $version = $text
        $parsedText = $null
        $parsedNumber = $null
        if ($text -and $number -and [version]::TryParse($text, [ref]$parsedText) -and [version]::TryParse($number, [ref]$parsedNumber)) {
            # Compare with missing parts as 0, so '8.9' and 8.9.0.0 agree.
            $normalised = [version]('{0}.{1}.{2}.{3}' -f $parsedText.Major, $parsedText.Minor, [Math]::Max($parsedText.Build, 0), [Math]::Max($parsedText.Revision, 0))
            if ($normalised -ne $parsedNumber) {
                $version = $number
                $note = "The installer's product version text is '$text', but its version numbers are $number. Silentwrap uses $number."
            }
        }
        if (-not $version) {
            $version = Get-SWPropertyValue -InputObject $VersionInfo -Name 'FileVersion'
        }
    }

    return [pscustomobject]@{
        Version = $version
        Note    = $note
    }
}
