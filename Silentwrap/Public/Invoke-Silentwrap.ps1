function Invoke-Silentwrap {
    <#
    .SYNOPSIS
    Turns an installer into a tested Intune package in one step.

    .DESCRIPTION
    Runs the whole Silentwrap flow for one installer:

    1. Get-SWInstallerInfo: identifies the installer and its silent switches.
    2. New-SWPackage: creates the PSAppDeployToolkit v4 package.
    3. Test-SWPackage: installs, detects, uninstalls and detects again in
       Windows Sandbox, correcting the uninstall name if needed.
    4. New-SWIntuneWin: builds the .intunewin file, only if the test passed.
    5. Export-SWReport: writes report.md (always) and intune.json (only if
       the test passed).

    It stops after step 1 when the installer is not recognised, because
    Silentwrap does not guess switches. When the test fails, no .intunewin is
    built, the report says why and the result's Passed is $false.

    The result has the paths of everything that was made and the Intune
    settings to enter in the Intune admin center.

    .PARAMETER Path
    The .msi or .exe installer.

    .PARAMETER OutputPath
    The folder in which the package folder is created.

    .PARAMETER AppName
    The application name. Defaults to the product name from the installer.

    .PARAMETER AppVendor
    The publisher. Defaults to the publisher from the installer.

    .PARAMETER AppVersion
    The application version. Needed when the installer has no version information.

    .PARAMETER TestHost
    Sandbox (default) or Local. See Test-SWPackage.

    .PARAMETER TimeoutMinutes
    The time limit for each of install and uninstall. The default is 30.

    .PARAMETER AllowNetwork
    Turns on networking in the Sandbox, for installers that download during install.

    .PARAMETER Force
    Replaces an existing package folder that Silentwrap created.

    .EXAMPLE
    Invoke-Silentwrap -Path .\npp.8.9.9.1.Installer.x64.exe -OutputPath C:\Packages

    Packages Notepad++, proves it in Windows Sandbox, builds the .intunewin
    and writes the report.

    .EXAMPLE
    $result = Invoke-Silentwrap -Path .\setup.exe -OutputPath C:\Packages
    $result.IntuneApp | Format-List

    Shows the Intune settings after a passed run.

    .OUTPUTS
    Silentwrap.Result
    #>
    [CmdletBinding()]
    [OutputType('Silentwrap.Result')]
    param(
        [Parameter(Mandatory, Position = 0)]
        [ValidateNotNullOrEmpty()]
        [string]$Path,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$OutputPath,

        [string]$AppName,

        [string]$AppVendor,

        [string]$AppVersion,

        [ValidateSet('Sandbox', 'Local')]
        [string]$TestHost = 'Sandbox',

        [ValidateRange(1, 240)]
        [int]$TimeoutMinutes = 30,

        [switch]$AllowNetwork,

        [switch]$Force
    )

    Write-Verbose 'Step 1 of 5: identifying the installer.'
    $info = Get-SWInstallerInfo -Path $Path -ErrorAction Stop
    if ($info.InstallerType -eq 'Unknown') {
        Write-Error -Message "Silentwrap could not recognise '$($info.FileName)', so it stopped: it does not guess silent switches. $(@($info.Warnings) -join ' ')" -Category InvalidData -TargetObject $Path
        return
    }

    Write-Verbose "Step 2 of 5: creating the PSADT package ($($info.InstallerType), $($info.Confidence) confidence)."
    $packageParameters = @{ InstallerInfo = $info; OutputPath = $OutputPath; Force = $Force; ErrorAction = 'Stop' }
    foreach ($name in @('AppName', 'AppVendor', 'AppVersion')) {
        if ($PSBoundParameters.ContainsKey($name)) {
            $packageParameters[$name] = $PSBoundParameters[$name]
        }
    }
    $package = New-SWPackage @packageParameters
    if ($null -eq $package) {
        return
    }

    Write-Verbose "Step 3 of 5: testing the package ($TestHost)."
    $test = Test-SWPackage -PackageRoot $package.Path -TestHost $TestHost -TimeoutMinutes $TimeoutMinutes -AllowNetwork:$AllowNetwork -ErrorAction Stop

    $intuneWin = $null
    if ($test.Passed) {
        Write-Verbose 'Step 4 of 5: building the .intunewin file.'
        $intuneWin = New-SWIntuneWin -PackageRoot $package.Path -ErrorAction Stop
    }
    else {
        Write-Warning ('The test failed, so no .intunewin file was built: {0}' -f (@($test.Failures) -join ' '))
    }

    Write-Verbose 'Step 5 of 5: writing the report.'
    $report = Export-SWReport -PackageRoot $package.Path -ErrorAction Stop -WarningAction SilentlyContinue

    $intuneWinPath = $null
    if ($intuneWin) {
        $intuneWinPath = $intuneWin.IntuneWinPath
    }
    $output = New-Object -TypeName PSObject -Property ([ordered]@{
            Passed         = [bool]$test.Passed
            AppName        = $package.AppName
            AppVersion     = Get-SWPropertyValue $report 'IntuneApp.displayVersion'
            InstallerType  = $info.InstallerType
            PackageRoot    = $package.Path
            IntuneWinPath  = $intuneWinPath
            ReportPath     = $report.ReportPath
            IntuneJsonPath = $report.IntuneJsonPath
            Failures       = @($test.Failures)
            IntuneApp      = $report.IntuneApp
            Installer      = $info
            Package        = $package
            Test           = $test
            IntuneWin      = $intuneWin
        })
    if (-not $output.AppVersion) {
        $output.AppVersion = $package.AppVersion
    }
    $output.PSObject.TypeNames.Insert(0, 'Silentwrap.Result')
    $output
}
