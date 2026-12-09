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

function Test-SWIsElevated {
    <#
    .SYNOPSIS
    Returns $true when PowerShell runs as an administrator on Windows.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object -TypeName System.Security.Principal.WindowsPrincipal -ArgumentList $identity
    return $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
}
