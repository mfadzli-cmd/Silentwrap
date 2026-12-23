function ConvertTo-SWGuiRunParameter {
    <#
    .SYNOPSIS
    Turns what the Silentwrap window shows into parameters for Invoke-Silentwrap.

    .DESCRIPTION
    The window fills its boxes from Get-SWInstallerInfo, and the person can
    change them. Only a value that differs from what was detected is passed
    on, so an untouched run is exactly the same as running Invoke-Silentwrap
    with just -Path and -OutputPath, and the report shows switches from the
    rules as detected rather than given by the user.

    Returns a hashtable of parameters, or writes an error and returns nothing
    when the values can't make a valid run.

    .PARAMETER InstallerInfo
    The result of Get-SWInstallerInfo for the installer.

    .PARAMETER AISuggestion
    The switches AI assist suggested, if any. When the switch boxes still
    hold exactly these switches, the suggestion is passed on instead, so the
    report labels them AI-suggested. When the person changed them, they are
    the person's own switches.

    .PARAMETER Form
    The values in the window: OutputPath, AppName, AppVendor, AppVersion,
    InstallArguments, UninstallArguments, TestHost, TimeoutMinutes,
    AllowNetwork, Force and AIFix (retry with AI-fixed switches after a failed test).
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [object]$InstallerInfo,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$Form,

        [AllowNull()]
        [object]$AISuggestion
    )

    $read = {
        param([string]$Name)
        if ($Form.Contains($Name) -and $null -ne $Form[$Name]) {
            return ([string]$Form[$Name]).Trim()
        }
        return ''
    }

    $outputPath = & $read 'OutputPath'
    if (-not $outputPath) {
        Write-Error -Message 'Choose an output folder for the package.' -Category InvalidArgument
        return
    }

    $parameters = @{
        Path       = [string]$InstallerInfo.Path
        OutputPath = $outputPath
        Quiet      = $false
    }

    # App details: passed on only when they were changed.
    $detected = @{
        AppName    = [string]$InstallerInfo.ProductName
        AppVendor  = [string]$InstallerInfo.Publisher
        AppVersion = [string]$InstallerInfo.ProductVersion
    }
    if (-not (& $read 'AppVersion') -and -not $detected.AppVersion.Trim()) {
        Write-Error -Message ('Silentwrap could not find a version in {0} or its file name. Type the app''s version in the Version box (for example 3.0.24), then click Package and test again.' -f @(([string]$InstallerInfo.Path) -split '[\\/]')[-1]) -Category InvalidArgument
        return
    }
    foreach ($name in @('AppName', 'AppVendor', 'AppVersion')) {
        $value = & $read $name
        if ($value -and $value -ne $detected[$name].Trim()) {
            $parameters[$name] = $value
        }
    }

    # Silent switches: an MSI always uses the Windows Installer switches.
    $type = [string]$InstallerInfo.InstallerType
    if ($type -ne 'Msi') {
        $install = & $read 'InstallArguments'
        $uninstall = & $read 'UninstallArguments'
        if ($type -eq 'Unknown') {
            if (-not $install) {
                Write-Error -Message 'Silentwrap did not recognise this installer, so enter the silent install switches from the vendor''s documentation. The test will prove them.' -Category InvalidArgument
                return
            }
            $parameters.InstallArguments = $install
            # Left out, PSADT runs the app's registered uninstall command as it is.
            if ($uninstall) {
                $parameters.UninstallArguments = $uninstall
            }
        }
        else {
            if ($install -ne ([string]$InstallerInfo.InstallArguments).Trim()) {
                if (-not $install) {
                    Write-Error -Message 'The silent install switches are empty. Enter them, or identify the installer again to get the detected ones back.' -Category InvalidArgument
                    return
                }
                $parameters.InstallArguments = $install
            }
            if ($uninstall -ne ([string]$InstallerInfo.UninstallArguments).Trim()) {
                $parameters.UninstallArguments = $uninstall
            }
        }
    }

    if ($null -ne $AISuggestion -and $type -ne 'Msi' -and
        (& $read 'InstallArguments') -eq ([string]$AISuggestion.InstallArguments).Trim() -and
        (& $read 'UninstallArguments') -eq ([string]$AISuggestion.UninstallArguments).Trim()) {
        $parameters.Remove('InstallArguments')
        $parameters.Remove('UninstallArguments')
        $parameters.AISuggestion = $AISuggestion
        if ([string](Get-SWPropertyValue $AISuggestion 'Purpose') -eq 'Fix') {
            # A fix replaces the failed package it was made for; its attempts stay on record.
            $parameters.Force = $true
        }
    }
    if ($type -ne 'Msi' -and $Form.Contains('AIFix') -and [bool]$Form['AIFix']) {
        $parameters.AIFix = $true
    }

    $testHost = & $read 'TestHost'
    if ($testHost) {
        if ($testHost -notin @('Sandbox', 'Local')) {
            Write-Error -Message "The test host must be Sandbox or Local, not '$testHost'." -Category InvalidArgument
            return
        }
        $parameters.TestHost = $testHost
    }

    $timeoutText = & $read 'TimeoutMinutes'
    if ($timeoutText) {
        $minutes = 0
        if (-not [int]::TryParse($timeoutText, [ref]$minutes) -or $minutes -lt 1 -or $minutes -gt 240) {
            Write-Error -Message "The time limit must be a whole number of minutes from 1 to 240, not '$timeoutText'." -Category InvalidArgument
            return
        }
        $parameters.TimeoutMinutes = $minutes
    }

    foreach ($name in @('AllowNetwork', 'Force')) {
        if ($Form.Contains($name) -and [bool]$Form[$name]) {
            $parameters[$name] = $true
        }
    }
    return $parameters
}
