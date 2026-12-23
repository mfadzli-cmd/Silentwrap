function Get-SWFileNameVersion {
    <#
    .SYNOPSIS
    Reads an app name and version from an installer's file name, such as 'vlc-3.0.24-win64.exe'.

    .DESCRIPTION
    Used only when the installer itself has no version, as with many NSIS
    installers that don't set a version resource. Looks for the first
    version-like part of the name: two to four numbers separated by dots,
    optionally after a 'v' (3.0.24, v1.2, 8.6.9.0). Numbers joined to
    letters, like 'win64', and numbers without dots, like '7z2409', are
    not taken. Name is the text before
    the version, without separators, or $null when the version comes first.
    Returns $null when the name holds no version.

    .PARAMETER FileName
    The file name, with or without the folder.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$FileName
    )

    # Split on both kinds of slash, so a Windows path also works elsewhere.
    $leaf = @($FileName -split '[\\/]')[-1]
    $base = [System.IO.Path]::GetFileNameWithoutExtension($leaf)
    $match = [regex]::Match($base, '(?<![0-9A-Za-z])(?<!\d\.)[vV]?(?<version>\d{1,9}(?:\.\d{1,9}){1,3})(?!\.?\d)')
    if (-not $match.Success) {
        return $null
    }
    $name = $base.Substring(0, $match.Index).Trim(' ', '-', '_', '.')
    if (-not $name) {
        $name = $null
    }
    return [pscustomobject]@{
        Name    = $name
        Version = $match.Groups['version'].Value
    }
}
