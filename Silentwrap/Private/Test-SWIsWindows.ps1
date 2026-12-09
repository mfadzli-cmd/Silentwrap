function Test-SWIsWindows {
    <#
    .SYNOPSIS
    Returns $true when running on Windows.

    .DESCRIPTION
    $IsWindows does not exist in Windows PowerShell 5.1, so this checks the
    platform directly. It is a function so tests can mock it.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    return [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT
}
