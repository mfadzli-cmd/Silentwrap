function Test-SWPrerequisite {
    <#
    .SYNOPSIS
    Checks that this PC can run Silentwrap, and says how to fix what is missing.

    .DESCRIPTION
    Run this once after you install Silentwrap, or when a test will not start.
    It checks:

    - Windows: Silentwrap creates and tests packages on Windows only.
    - Windows edition: Windows Sandbox needs Pro, Enterprise or Education
      (not Home), build 18305 or later.
    - Virtualization: must be turned on in the BIOS or UEFI.
    - Windows Sandbox: the optional feature must be turned on.
    - Running Sandbox: Windows allows only one at a time.
    - PowerShell and execution policy.
    - PSAppDeployToolkit and IntuneWinAppUtil: whether the pinned versions
      are already in the Silentwrap cache. If not, they are downloaded the
      first time they are needed, which needs the PowerShell Gallery and
      GitHub to be reachable (checked unless you pass -SkipNetwork).

    Each check returns one result with a Status of Pass, Warning, Fail or
    Info, what was found, and how to fix it. Nothing is changed or installed.

    .PARAMETER SkipNetwork
    Does not check whether the download sites can be reached.

    .EXAMPLE
    Test-SWPrerequisite

    Shows a table of the checks.

    .EXAMPLE
    Test-SWPrerequisite | Where-Object Status -eq 'Fail' | Format-List Check, Detail, Fix

    Shows only what must be fixed, with the steps.

    .OUTPUTS
    Silentwrap.Prerequisite
    #>
    [CmdletBinding()]
    [OutputType('Silentwrap.Prerequisite')]
    param(
        [switch]$SkipNetwork
    )

    $new = {
        param([string]$Check, [string]$Status, [string]$Detail, [string]$Fix)
        $result = New-Object -TypeName PSObject -Property ([ordered]@{
                Check  = $Check
                Status = $Status
                Detail = $Detail
                Fix    = $Fix
            })
        $result.PSObject.TypeNames.Insert(0, 'Silentwrap.Prerequisite')
        $result
    }

    $psVersion = $PSVersionTable.PSVersion
    $shellName = 'Windows PowerShell'
    if ($PSVersionTable.PSEdition -eq 'Core') {
        $shellName = 'PowerShell'
    }
    & $new 'PowerShell' 'Pass' ('{0} {1}.' -f $shellName, $psVersion) ''

    if (-not (Test-SWIsWindows)) {
        & $new 'Windows' 'Fail' 'This is not Windows. Get-SWInstallerInfo works here, but creating and testing packages needs Windows.' 'Run Silentwrap on Windows 10 or 11 Pro, Enterprise or Education.'
        return
    }

    $edition = $null
    try {
        $edition = Get-SWWindowsEdition
    }
    catch {
        & $new 'Windows edition' 'Warning' ('Could not read the Windows edition: {0}' -f $_.Exception.Message) ''
    }
    if ($edition) {
        $name = '{0} (edition {1}, build {2})' -f $edition.ProductName, $edition.EditionId, $edition.Build
        if ($edition.EditionId -like 'Core*') {
            & $new 'Windows edition' 'Fail' ('{0}. Windows Home does not include Windows Sandbox.' -f $name) 'Upgrade to Windows Pro, Enterprise or Education, or test on another PC.'
        }
        elseif ($edition.EditionId -like 'Server*') {
            & $new 'Windows edition' 'Fail' ('{0}. Windows Server does not include Windows Sandbox.' -f $name) 'Run the test on a PC with Windows 10 or 11 Pro, Enterprise or Education.'
        }
        elseif ($edition.Build -gt 0 -and $edition.Build -lt 18305) {
            & $new 'Windows edition' 'Fail' ('{0}. Windows Sandbox needs build 18305 (Windows 10 1903) or later.' -f $name) 'Update Windows.'
        }
        else {
            & $new 'Windows edition' 'Pass' $name ''
        }
    }

    switch (Get-SWVirtualizationState) {
        'Enabled' {
            & $new 'Virtualization' 'Pass' 'Hardware virtualization is turned on.' ''
        }
        'Disabled' {
            & $new 'Virtualization' 'Fail' 'Hardware virtualization is turned off, so Windows Sandbox cannot start.' 'Turn on Intel VT-x or AMD-V (often called "Virtualization Technology" or "SVM") in the BIOS or UEFI settings.'
        }
        default {
            & $new 'Virtualization' 'Warning' 'Could not tell whether hardware virtualization is on.' 'If Windows Sandbox does not start, check that virtualization is turned on in the BIOS or UEFI settings.'
        }
    }

    if (Test-SWSandboxInstalled) {
        & $new 'Windows Sandbox' 'Pass' 'The Windows Sandbox feature is turned on.' ''
        if (@(Get-SWSandboxProcess).Count -gt 0) {
            & $new 'Running Sandbox' 'Warning' 'Windows Sandbox is open. Windows allows only one at a time, so a test cannot start now.' 'Close Windows Sandbox before you run Test-SWPackage or Invoke-Silentwrap.'
        }
        else {
            & $new 'Running Sandbox' 'Pass' 'No Windows Sandbox is open.' ''
        }
    }
    else {
        & $new 'Windows Sandbox' 'Fail' 'The Windows Sandbox feature is not turned on.' 'Run "Enable-WindowsOptionalFeature -Online -FeatureName Containers-DisposableClientVM -All" as an administrator, or turn on "Windows Sandbox" in Windows Features, then restart.'
    }

    $policy = [string](Get-ExecutionPolicy)
    if ($policy -in @('Restricted', 'AllSigned')) {
        & $new 'Execution policy' 'Warning' ('The execution policy is {0}, which stops the Silentwrap module from loading.' -f $policy) 'Run "Set-ExecutionPolicy -Scope Process -ExecutionPolicy RemoteSigned" in this window.'
    }
    else {
        & $new 'Execution policy' 'Pass' ('The execution policy is {0}.' -f $policy) ''
    }

    $cache = Get-SWCachePath
    $psadt = $script:SWDependencies.PSAppDeployToolkit
    $psadtPath = Join-Path -Path $cache -ChildPath ('Modules/PSAppDeployToolkit/{0}/PSAppDeployToolkit.psd1' -f $psadt.Version)
    $psadtCached = Test-Path -LiteralPath $psadtPath -PathType Leaf
    $tool = $script:SWDependencies.IntuneWinAppUtil
    $toolPath = Join-Path -Path $cache -ChildPath ('Tools/IntuneWinAppUtil/{0}/IntuneWinAppUtil.exe' -f $tool.Version)
    $toolCached = Test-Path -LiteralPath $toolPath -PathType Leaf

    if ($psadtCached) {
        & $new 'PSAppDeployToolkit' 'Pass' ('Version {0} is in the cache: {1}' -f $psadt.Version, (Split-Path -Path $psadtPath -Parent)) ''
    }
    else {
        & $new 'PSAppDeployToolkit' 'Info' ('Version {0} is downloaded from the PowerShell Gallery the first time a package is created.' -f $psadt.Version) ''
    }
    if ($toolCached) {
        & $new 'IntuneWinAppUtil' 'Pass' ('Version {0} is in the cache: {1}' -f $tool.Version, $toolPath) ''
    }
    else {
        & $new 'IntuneWinAppUtil' 'Info' ('Version {0} is downloaded from GitHub the first time a .intunewin is built.' -f $tool.Version) ''
    }

    if ($SkipNetwork -or ($psadtCached -and $toolCached)) {
        return
    }
    $sites = @()
    if (-not $psadtCached) {
        $sites += @{ Name = 'PowerShell Gallery'; Uri = 'https://www.powershellgallery.com/api/v2/' }
    }
    if (-not $toolCached) {
        $sites += @{ Name = 'GitHub'; Uri = 'https://raw.githubusercontent.com/' }
    }
    foreach ($site in $sites) {
        if (Test-SWUrlReachable -Uri $site.Uri) {
            & $new ('Network: ' + $site.Name) 'Pass' ('{0} can be reached.' -f $site.Uri) ''
        }
        else {
            & $new ('Network: ' + $site.Name) 'Warning' ('{0} could not be reached, so the first download will fail.' -f $site.Uri) 'Check the proxy or firewall, or run Silentwrap once on a network that allows it, so the tools are cached.'
        }
    }
}
