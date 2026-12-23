function Get-SWPackageFolderName {
    <#
    .SYNOPSIS
    Returns the name of an app's package folder, for example Notepad_8.9.9.1.

    .PARAMETER Name
    The app name.

    .PARAMETER Version
    The app version.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyString()]
        [string]$Name,

        [AllowEmptyString()]
        [string]$Version
    )

    $folderName = [regex]::Replace(('{0}_{1}' -f $Name, $Version), '[^A-Za-z0-9._-]+', '_')
    $folderName = [regex]::Replace($folderName, '_{2,}', '_').Trim('_', '.')
    if ($folderName.Length -gt 80) {
        $folderName = $folderName.Substring(0, 80).Trim('_', '.')
    }
    return $folderName
}
