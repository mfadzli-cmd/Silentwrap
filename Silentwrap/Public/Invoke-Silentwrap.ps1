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
    Silentwrap does not guess switches. If the vendor documents silent
    switches, give them with -InstallArguments and -UninstallArguments and
    the test proves them. When the test fails, no .intunewin is
    built, the report says why and the result's Passed is $false.

    The result has the paths of everything that was made and the Intune
    settings to enter in the Intune admin center.

    While it runs, it writes one status line per step to the console and
    shows a progress bar during the test. The status lines go to the
    information stream, not the pipeline, so they never mix with the result.
    Use -Quiet to turn them off.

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

    .PARAMETER InstallArguments
    For .exe installers: silent install switches to use instead of the
    detected ones. Required for an installer Silentwrap does not recognise.
    See New-SWPackage.

    .PARAMETER UninstallArguments
    For .exe installers: silent switches for the app's uninstaller, used
    instead of the detected ones. See New-SWPackage.

    .PARAMETER AIAssist
    When Silentwrap doesn't recognise the installer and no -InstallArguments
    are given, asks your AI provider to research the switches (see
    Get-SWAISuggestion and Set-SWAIConfiguration). The suggestion must pass
    the safety checks and then the Sandbox test, and the report labels it
    AI-suggested and shows what was sent. Needs AI assist turned on with
    your own API key.

    .PARAMETER AISuggestion
    Switches already suggested by Get-SWAISuggestion for this installer.
    See New-SWPackage.

    .PARAMETER TestHost
    Sandbox (default) or Local. See Test-SWPackage.

    .PARAMETER TimeoutMinutes
    The time limit for each of install and uninstall. The default is 30.

    .PARAMETER AllowNetwork
    Turns on networking in the Sandbox, for installers that download during install.

    .PARAMETER Force
    Replaces an existing package folder that Silentwrap created.

    .PARAMETER Quiet
    Writes no status lines, for scripts and scheduled runs. Errors, warnings
    and the result object are unchanged.

    .EXAMPLE
    Invoke-Silentwrap -Path .\npp.8.9.9.1.Installer.x64.exe -OutputPath C:\Packages

    Packages Notepad++, proves it in Windows Sandbox, builds the .intunewin
    and writes the report.

    .EXAMPLE
    Invoke-Silentwrap -Path .\vendor-setup.exe -OutputPath C:\Packages -InstallArguments '-silent -accepteula' -UninstallArguments '-silent'

    Packages an installer that Silentwrap does not recognise, with switches
    from the vendor's documentation, and proves them in Windows Sandbox.

    .EXAMPLE
    Invoke-Silentwrap -Path .\vendor-setup.exe -OutputPath C:\Packages -AIAssist

    Packages an installer that Silentwrap does not recognise, with switches
    that your AI provider researched, and proves them in Windows Sandbox.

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

        [ValidateNotNullOrEmpty()]
        [string]$InstallArguments,

        [AllowEmptyString()]
        [string]$UninstallArguments,

        [switch]$AIAssist,

        [PSTypeName('Silentwrap.AISuggestion')]
        [psobject]$AISuggestion,

        [ValidateSet('Sandbox', 'Local')]
        [string]$TestHost = 'Sandbox',

        [ValidateRange(1, 240)]
        [int]$TimeoutMinutes = 30,

        [switch]$AllowNetwork,

        [switch]$Force,

        [switch]$Quiet
    )

    # Status lines for the person watching; -Quiet turns them off.
    $status = {
        param([string]$Step, [string]$Message, $Color, [switch]$NoIndent)
        if ($Quiet) {
            return
        }
        $parameters = @{ Step = $Step; Message = $Message; NoIndent = $NoIndent }
        if ($null -ne $Color) {
            $parameters.Color = $Color
        }
        Write-SWStatus @parameters
    }
    $hostName = 'Windows Sandbox'
    if ($TestHost -eq 'Local') {
        $hostName = 'this machine (Local test host)'
    }

    Write-Verbose 'Step 1 of 5: identifying the installer.'
    $info = Get-SWInstallerInfo -Path $Path -ErrorAction Stop
    & $status -NoIndent -Message ('Silentwrap {0}: {1}' -f $MyInvocation.MyCommand.Module.Version, $info.FileName)
    if ($info.InstallerType -eq 'Unknown' -and -not $InstallArguments -and -not $AISuggestion -and $AIAssist) {
        $configuration = Get-SWAIConfiguration
        & $status '[1/5] Identify' ('Not recognised. Asking {0} ({1}) to research the switches (AI assist).' -f $configuration.ProviderName, $configuration.Model) Yellow
        $AISuggestion = Get-SWAISuggestion -InstallerInfo $info -Confirm:$false -ErrorAction Stop
        if ($AISuggestion -and $AISuggestion.Accepted) {
            & $status '' ('AI-suggested switches: {0} ({1} confidence). The test will prove them.' -f $AISuggestion.InstallArguments, $AISuggestion.Confidence)
        }
        else {
            $why = 'AI assist found no usable switches.'
            if ($AISuggestion) {
                $why = 'AI assist found no usable switches: ' + (@($AISuggestion.Problems) -join ' ')
                if ($AISuggestion.Reasoning) {
                    $why += ' ' + $AISuggestion.Reasoning
                }
            }
            & $status '' $why Yellow
            Write-Error -Message "$why Give the vendor's switches with -InstallArguments, and the test will prove them." -Category InvalidData -TargetObject $Path
            return
        }
    }
    if ($AISuggestion -and -not $InstallArguments) {
        $InstallArguments = $AISuggestion.InstallArguments
    }
    if ($info.InstallerType -eq 'Unknown' -and -not $InstallArguments) {
        & $status '[1/5] Identify' 'Not recognised. Silentwrap stops here rather than guess silent switches.' Yellow
        & $status '' 'If the vendor documents silent switches, run again with -InstallArguments (and -UninstallArguments), or with -AIAssist to let your AI provider research them.'
        Write-Error -Message "Silentwrap could not recognise '$($info.FileName)', so it stopped: it does not guess silent switches. If the vendor documents them, give them with -InstallArguments and -UninstallArguments, and the test will prove them. $(@($info.Warnings) -join ' ')" -Category InvalidData -TargetObject $Path
        return
    }

    if ($info.InstallerType -eq 'Unknown' -and $AISuggestion) {
        if (-not $AIAssist) {
            & $status '[1/5] Identify' 'Not recognised; using the AI-suggested switches.'
        }
    }
    elseif ($info.InstallerType -eq 'Unknown') {
        & $status '[1/5] Identify' 'Not recognised; using the switches you gave.'
    }
    else {
        & $status '[1/5] Identify' ('{0} installer, {1} confidence.' -f $info.InstallerType, $info.Confidence)
    }
    $switches = $info.InstallArguments
    if ($InstallArguments) {
        $switches = $InstallArguments
    }
    if ($info.InstallerType -ne 'Msi' -and $switches) {
        & $status '' ('Silent install switches: {0}' -f $switches)
    }

    Write-Verbose "Step 2 of 5: creating the PSADT package ($($info.InstallerType), $($info.Confidence) confidence)."
    $packageParameters = @{ InstallerInfo = $info; OutputPath = $OutputPath; Force = $Force; ErrorAction = 'Stop' }
    foreach ($name in @('AppName', 'AppVendor', 'AppVersion', 'InstallArguments', 'UninstallArguments')) {
        if ($PSBoundParameters.ContainsKey($name)) {
            $packageParameters[$name] = $PSBoundParameters[$name]
        }
    }
    if ($AISuggestion) {
        # New-SWPackage takes the switches from the suggestion and records where they came from.
        $packageParameters.AISuggestion = $AISuggestion
        if (-not $PSBoundParameters.ContainsKey('InstallArguments')) {
            $packageParameters.Remove('InstallArguments')
        }
    }
    $package = New-SWPackage @packageParameters
    if ($null -eq $package) {
        return
    }
    & $status '[2/5] Package' ('{0} {1}: {2}' -f $package.AppName, $package.AppVersion, $package.Path)

    Write-Verbose "Step 3 of 5: testing the package ($TestHost)."
    & $status '[3/5] Test' ('Installing and uninstalling in {0}. This usually takes a few minutes.' -f $hostName)
    $test = Test-SWPackage -PackageRoot $package.Path -TestHost $TestHost -TimeoutMinutes $TimeoutMinutes -AllowNetwork:$AllowNetwork -ErrorAction Stop
    if ($test.Passed) {
        & $status '' ('Passed: installed in {0} s, detected, uninstalled in {1} s, gone.' -f $test.InstallSeconds, $test.UninstallSeconds) Green
    }
    else {
        & $status '' 'Failed.' Red
    }
    if ($test.CorrectedDuringTest -or $test.Retested) {
        & $status '' ('Registered as ''{0}'', so the uninstall step was corrected.' -f (Get-SWPropertyValue $test 'ObservedApp.DisplayName'))
    }

    $intuneWin = $null
    if ($test.Passed) {
        Write-Verbose 'Step 4 of 5: building the .intunewin file.'
        $intuneWin = New-SWIntuneWin -PackageRoot $package.Path -ErrorAction Stop
        & $status '[4/5] Build' $intuneWin.IntuneWinPath
    }
    else {
        & $status '[4/5] Build' 'Skipped, because the test failed.' Yellow
        Write-Warning ('The test failed, so no .intunewin file was built: {0}' -f (@($test.Failures) -join ' '))
    }

    Write-Verbose 'Step 5 of 5: writing the report.'
    $report = Export-SWReport -PackageRoot $package.Path -ErrorAction Stop -WarningAction SilentlyContinue
    & $status '[5/5] Report' $report.ReportPath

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

    & $status -NoIndent -Message ''
    if ($output.Passed) {
        & $status -NoIndent -Color Green -Message ('PASSED  {0} {1} is ready for Intune. The settings to enter are in {2}.' -f $output.AppName, $output.AppVersion, (Split-Path -Path $report.IntuneJsonPath -Leaf))
    }
    else {
        & $status -NoIndent -Color Red -Message ('FAILED  {0}. See the report for the logs and what to try.' -f $output.AppName)
    }
    $output
}
