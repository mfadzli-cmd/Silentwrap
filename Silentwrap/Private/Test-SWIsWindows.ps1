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

function Start-SWElevatedPowerShell {
    <#
    .SYNOPSIS
    Starts Windows PowerShell as an administrator, which shows the Windows UAC prompt.

    .DESCRIPTION
    Silentwrap itself never needs administrator rights for a Windows Sandbox
    test: the installer runs as an administrator inside the Sandbox. Only two
    things need them on this PC, and both ask first: turning on the Windows
    Sandbox feature, and the Local test host. Returns $true when the process
    started, $false when the person declined the UAC prompt.

    .PARAMETER Command
    The PowerShell command to run.

    .PARAMETER NoExit
    Keeps the window open afterwards, so the person can read the result.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$Command,

        [switch]$NoExit
    )

    $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass')
    if ($NoExit) {
        $arguments += '-NoExit'
    }
    $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($Command))
    $arguments += @('-EncodedCommand', $encoded)
    if (-not $PSCmdlet.ShouldProcess('Windows PowerShell', 'Start as administrator')) {
        return $false
    }
    try {
        Start-Process -FilePath 'powershell.exe' -ArgumentList $arguments -Verb RunAs -ErrorAction Stop | Out-Null
        return $true
    }
    catch {
        # Declining the UAC prompt lands here.
        Write-Verbose "Not started as administrator: $($_.Exception.Message)"
        return $false
    }
}
