# Small wrappers around the system queries Test-SWPrerequisite makes, so the
# unit tests can replace them.

function Get-SWWindowsEdition {
    <#
    .SYNOPSIS
    Returns the Windows edition ID, product name and build number from the registry.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    $values = Get-ItemProperty -LiteralPath 'Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop
    return [pscustomobject]@{
        EditionId   = [string](Get-SWPropertyValue $values 'EditionID')
        ProductName = [string](Get-SWPropertyValue $values 'ProductName')
        Build       = [int](Get-SWPropertyValue $values 'CurrentBuildNumber')
    }
}

function Get-SWVirtualizationState {
    <#
    .SYNOPSIS
    Returns Enabled, Disabled or Unknown for hardware virtualization.

    .DESCRIPTION
    When a hypervisor is already running (Hyper-V, or Windows Sandbox's own),
    virtualization is on, even though the processor then reports its firmware
    setting as off.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    try {
        $system = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop
        if ($system.HypervisorPresent) {
            return 'Enabled'
        }
        $processors = @(Get-CimInstance -ClassName Win32_Processor -ErrorAction Stop)
        if (@($processors | Where-Object { $_.VirtualizationFirmwareEnabled }).Count -gt 0) {
            return 'Enabled'
        }
        return 'Disabled'
    }
    catch {
        return 'Unknown'
    }
}

function Test-SWSandboxInstalled {
    <#
    .SYNOPSIS
    Returns $true when the Windows Sandbox feature is turned on.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    $executable = Join-Path -Path $env:WINDIR -ChildPath 'System32\WindowsSandbox.exe'
    if (Test-Path -LiteralPath $executable -PathType Leaf) {
        return $true
    }
    return [bool](Get-Command -Name 'wsb.exe' -ErrorAction SilentlyContinue)
}

function Test-SWUrlReachable {
    <#
    .SYNOPSIS
    Returns $true when an HTTPS address answers within the time limit.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$Uri,

        [int]$TimeoutSeconds = 15
    )

    $previousProgress = $ProgressPreference
    $ProgressPreference = 'SilentlyContinue'
    try {
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -Uri $Uri -Method Head -UseBasicParsing -TimeoutSec $TimeoutSeconds -ErrorAction Stop | Out-Null
        return $true
    }
    catch {
        return $false
    }
    finally {
        $ProgressPreference = $previousProgress
    }
}
