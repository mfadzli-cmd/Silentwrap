function Get-SWInstallerRule {
    <#
    .SYNOPSIS
    Returns the installer type rules from Data/InstallerRules.psd1.

    .PARAMETER Id
    Returns only the rule with this Id.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [string]$Id
    )

    $rules = $script:SWRules.InstallerTypes
    if ($Id) {
        return $rules | Where-Object { $_.Id -eq $Id }
    }
    return $rules
}
