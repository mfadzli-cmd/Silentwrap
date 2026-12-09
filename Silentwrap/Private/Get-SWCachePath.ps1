function Get-SWCachePath {
    <#
    .SYNOPSIS
    Returns the folder where Silentwrap keeps downloaded tools and modules.

    .DESCRIPTION
    Defaults to %LOCALAPPDATA%\Silentwrap. The SILENTWRAP_HOME environment
    variable overrides it, for example on build agents or in tests.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    if ($env:SILENTWRAP_HOME) {
        return $env:SILENTWRAP_HOME
    }
    $base = [System.Environment]::GetFolderPath([System.Environment+SpecialFolder]::LocalApplicationData)
    return Join-Path -Path $base -ChildPath 'Silentwrap'
}
