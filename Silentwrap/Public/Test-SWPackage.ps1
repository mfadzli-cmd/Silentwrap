function Test-SWPackage {
    <#
    .SYNOPSIS
    Proves a package: installs it, checks detection, uninstalls it and checks again.

    .DESCRIPTION
    Runs the package made by New-SWPackage in a disposable Windows Sandbox,
    with the same command line Intune uses:

        Invoke-AppDeployToolkit.exe -DeploymentType Install -DeployMode Silent

    The test:

    1. records the uninstall registry entries
    2. installs the app
    3. finds the entry the install added. For an MSI the detection rule is
       the ProductCode; for an .exe the rule is made from this entry.
    4. checks that the detection rule finds the app
    5. uninstalls the app the same way
    6. checks that the detection rule no longer finds it

    For an .exe, if the app registered under a different name than the one
    the uninstall step looks for, the test corrects the name in its copy of
    the script before it uninstalls. Silentwrap then makes the same change to
    the package and checks that the result is byte for byte the script that
    ran. If it is not (or the correction failed), it runs the whole test
    again, so the result always belongs to the final script.

    Results, logs and the .wsb file are kept in <package>\Tests\<run id>\.
    The outcome and the proven detection rule are saved in silentwrap.json.

    Test hosts:
    - Sandbox (default): needs Windows 10 or 11 Pro, Enterprise or
      Education with the Windows Sandbox feature turned on. Only one Sandbox
      can run at a time.
    - Local: runs the same test on this machine. It installs and uninstalls
      the app for real, so it only runs on a throwaway machine that is
      marked with the environment variable SILENTWRAP_DISPOSABLE_MACHINE=1,
      such as a CI runner, and it must run as an administrator.

    .PARAMETER PackageRoot
    The package folder made by New-SWPackage (the one with silentwrap.json).
    Accepts the output of New-SWPackage from the pipeline.

    .PARAMETER TestHost
    Sandbox (default) or Local.

    .PARAMETER TimeoutMinutes
    The time limit for each of install and uninstall. The default is 30.

    .PARAMETER AllowNetwork
    Turns on networking in the Sandbox, for installers that download during install.

    .PARAMETER MemoryInMB
    Memory for the Sandbox. The default is 4096.

    .PARAMETER NoRetest
    Does not correct the uninstall name. The result then says which name the
    app registered under.

    .EXAMPLE
    New-SWPackage -Path .\setup.exe -OutputPath C:\Packages | Test-SWPackage

    Creates a package and proves it in Windows Sandbox.

    .EXAMPLE
    $result = Test-SWPackage -PackageRoot C:\Packages\Notepad_8.9
    $result.Failures

    Shows why a test failed.

    .EXAMPLE
    Test-SWPackage -PackageRoot .\out\WinMerge_2.16 -TestHost Local

    On a throwaway CI runner, proves the package on the runner itself.

    .OUTPUTS
    Silentwrap.TestResult
    #>
    [CmdletBinding()]
    [OutputType('Silentwrap.TestResult')]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipelineByPropertyName)]
        [Alias('Path')]
        [ValidateNotNullOrEmpty()]
        [string]$PackageRoot,

        [ValidateSet('Sandbox', 'Local')]
        [string]$TestHost = 'Sandbox',

        [ValidateRange(1, 240)]
        [int]$TimeoutMinutes = 30,

        [switch]$AllowNetwork,

        [ValidateRange(2048, 65536)]
        [int]$MemoryInMB = 4096,

        [switch]$NoRetest
    )

    process {
        $metadataPath = Join-Path -Path $PackageRoot -ChildPath 'silentwrap.json'
        if (-not (Test-Path -LiteralPath $metadataPath -PathType Leaf)) {
            Write-Error -Message "'$PackageRoot' is not a Silentwrap package: it has no silentwrap.json. Create one with New-SWPackage." -Category ObjectNotFound -TargetObject $PackageRoot
            return
        }
        $root = (Resolve-Path -LiteralPath $PackageRoot).Path
        $metadataPath = Join-Path -Path $root -ChildPath 'silentwrap.json'

        if (-not (Test-SWIsWindows)) {
            Write-Error -Message 'Testing a package needs Windows.' -Category NotImplemented -TargetObject $root
            return
        }
        if ($TestHost -eq 'Sandbox') {
            $problem = Test-SWSandboxAvailable
            if ($problem) {
                Write-Error -Message $problem -Category ResourceUnavailable -TargetObject $root
                return
            }
        }
        else {
            if ($env:SILENTWRAP_DISPOSABLE_MACHINE -ne '1') {
                Write-Error -Message 'The Local test host installs and uninstalls the app on this machine. It only runs on a throwaway machine marked with the environment variable SILENTWRAP_DISPOSABLE_MACHINE=1, such as a CI runner. Use -TestHost Sandbox instead.' -Category PermissionDenied -TargetObject $root
                return
            }
            if (-not (Test-SWIsElevated)) {
                Write-Error -Message 'The Local test host must run as an administrator, because the package installs for the device.' -Category PermissionDenied -TargetObject $root
                return
            }
        }

        $metadata = Get-Content -LiteralPath $metadataPath -Raw | ConvertFrom-Json
        $installerType = [string](Get-SWPropertyValue $metadata 'Installer.InstallerType')
        $productCode = [string](Get-SWPropertyValue $metadata 'Installer.ProductCode')
        $expectedName = [string](Get-SWPropertyValue $metadata 'App.UninstallDisplayName')
        $isMsi = $installerType -eq 'Msi'

        $rule = $null
        if ($isMsi -and $productCode) {
            $rule = [ordered]@{ Type = 'MsiProductCode'; ProductCode = $productCode }
        }

        $runParameters = @{
            Root           = $root
            TestHost       = $TestHost
            TimeoutMinutes = $TimeoutMinutes
            AllowNetwork   = $AllowNetwork
            MemoryInMB     = $MemoryInMB
        }
        $runs = New-Object -TypeName System.Collections.Generic.List[object]
        $extraFailures = New-Object -TypeName System.Collections.Generic.List[string]

        $first = Invoke-SWTestRun @runParameters -Mode Test -DetectionRule $rule -ExpectedDisplayName $expectedName -CorrectUninstallName:(-not $isMsi -and -not $NoRetest)
        $runs.Add($first)
        $final = $first
        $retested = $false
        $correctedDuringTest = $false
        $retestReason = $null

        $observedName = [string](Get-SWPropertyValue $first 'ObservedApp.DisplayName')
        if (-not $isMsi -and $observedName -and $observedName -ne $expectedName) {
            $retestReason = "The app registered in Add or Remove Programs as '$observedName', not '$expectedName'."
            if ($NoRetest) {
                $extraFailures.Add($retestReason + ' Run the test without -NoRetest to correct the uninstall step and test again.')
            }
            else {
                Write-Verbose "$retestReason Correcting the uninstall step."
                $scriptPath = Join-Path -Path $root -ChildPath 'Package/Invoke-AppDeployToolkit.ps1'
                $scriptText = ConvertTo-SWRenamedUninstall -ScriptText ([System.IO.File]::ReadAllText($scriptPath)) -DisplayName $observedName
                [System.IO.File]::WriteAllText($scriptPath, $scriptText, (New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $true))

                $blocks = Get-SWDeploymentBlock -InstallerType $installerType -FileName (Get-SWPropertyValue $metadata 'Installer.FileName') `
                    -InstallArguments (Get-SWPropertyValue $metadata 'Installer.InstallArguments') -UninstallArguments (Get-SWPropertyValue $metadata 'Installer.UninstallArguments') `
                    -UninstallDisplayName $observedName -CustomSwitches:((Get-SWPropertyValue $metadata 'Installer.SwitchesSource') -in @('User', 'AI'))
                $metadata.App.UninstallDisplayName = $observedName
                $metadata.Deployment.Uninstall = $blocks.Uninstall

                # The harness normally corrected its copy of the script before it uninstalled,
                # so the first run already proved the corrected uninstall. That only counts
                # when the package, corrected here the same way, is the script that ran.
                $correction = Get-SWPropertyValue $first 'UninstallNameCorrection'
                if ($correction -and -not (Get-SWPropertyValue $correction 'Error') -and [string](Get-SWPropertyValue $correction 'To') -eq $observedName) {
                    $correctedHash = (Get-FileHash -LiteralPath $scriptPath -Algorithm SHA256).Hash
                    if ($correctedHash -eq [string](Get-SWPropertyValue $correction 'ScriptSha256')) {
                        $correctedDuringTest = $true
                    }
                    else {
                        Write-Verbose 'The corrected package script differs from the one the test ran, so the whole test runs again.'
                    }
                }
                elseif ($correction) {
                    Write-Verbose ('The harness could not correct the uninstall step ({0}), so the whole test runs again.' -f (Get-SWPropertyValue $correction 'Error'))
                }
            }
            if (-not $NoRetest -and -not $correctedDuringTest) {
                Write-Verbose 'Testing the corrected package again.'
                $observedRule = Get-SWPropertyValue $first 'DetectionRule'
                if ($TestHost -eq 'Local' -and (Get-SWPropertyValue $first 'DetectedAfterUninstall') -ne $false) {
                    # The first uninstall looked for the wrong name, so the app is still on this
                    # machine. Remove it with the corrected script, so the second test starts clean.
                    $cleanup = Invoke-SWTestRun @runParameters -Mode Uninstall -DetectionRule $observedRule -ExpectedDisplayName $observedName
                    $runs.Add($cleanup)
                }

                $final = Invoke-SWTestRun @runParameters -Mode Test -DetectionRule $observedRule -ExpectedDisplayName $observedName
                $runs.Add($final)
                $retested = $true
            }
        }

        $failures = @(@(Get-SWPropertyValue $final 'Failures') + $extraFailures.ToArray() | Where-Object { $_ })
        $passed = [bool](Get-SWPropertyValue $final 'Passed') -and $extraFailures.Count -eq 0

        # Save the outcome next to the package.
        $testRecord = [ordered]@{
            FinishedAt          = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
            TestHost            = $TestHost
            Passed              = $passed
            Retested            = $retested
            CorrectedDuringTest = $correctedDuringTest
            RetestReason        = $retestReason
            DetectionRule       = Get-SWPropertyValue $final 'DetectionRule'
            ObservedApp         = Get-SWPropertyValue $final 'ObservedApp'
            Failures            = $failures
            Runs                = @($runs | ForEach-Object { [ordered]@{ Mode = $_.Mode; Passed = $_.Passed; RunPath = $_.RunPath } })
            # New-SWIntuneWin compares this, so only the package that was tested gets built.
            PackageHash         = Get-SWFolderHash -Path (Join-Path -Path $root -ChildPath 'Package')
        }
        $history = @(Get-SWPropertyValue $metadata 'Tests') + @($testRecord) | Where-Object { $null -ne $_ }
        $metadata | Add-Member -NotePropertyName 'Tests' -NotePropertyValue @($history) -Force
        if ($passed) {
            $metadata | Add-Member -NotePropertyName 'DetectionRule' -NotePropertyValue $testRecord.DetectionRule -Force
            # The test has confirmed the uninstall name, so the warning about it no longer applies.
            $metadata.Warnings = @($metadata.Warnings | Where-Object { $_ -notmatch 'is not confirmed until the Sandbox test' })
            # What the installed app registered in Add or Remove Programs. An installer's
            # version info can differ (Notepad++ 8.9.9.1 says "8.991"), and Intune should
            # show what the device shows.
            $observed = Get-SWPropertyValue $final 'ObservedApp'
            if ($observed) {
                $registered = [ordered]@{
                    DisplayName    = Get-SWPropertyValue $observed 'DisplayName'
                    DisplayVersion = Get-SWPropertyValue $observed 'DisplayVersion'
                    Publisher      = Get-SWPropertyValue $observed 'Publisher'
                }
                $metadata.App | Add-Member -NotePropertyName 'Registered' -NotePropertyValue $registered -Force
            }
        }
        else {
            # A failed test replaces any earlier proof: the package is not proven any more.
            $metadata.PSObject.Properties.Remove('DetectionRule')
        }
        [System.IO.File]::WriteAllText($metadataPath, ($metadata | ConvertTo-Json -Depth 10), (New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false))

        $output = New-Object -TypeName PSObject -Property ([ordered]@{
                Passed                 = $passed
                TestHost               = $TestHost
                PackageRoot            = $root
                AppName                = Get-SWPropertyValue $metadata 'App.Name'
                InstallerType          = $installerType
                InstallExitCode        = Get-SWPropertyValue $final 'Install.ExitCode'
                InstallOutcome         = Get-SWPropertyValue $final 'Install.Outcome'
                InstallSeconds         = Get-SWPropertyValue $final 'Install.DurationSeconds'
                DetectedAfterInstall   = Get-SWPropertyValue $final 'DetectedAfterInstall'
                UninstallExitCode      = Get-SWPropertyValue $final 'Uninstall.ExitCode'
                UninstallOutcome       = Get-SWPropertyValue $final 'Uninstall.Outcome'
                UninstallSeconds       = Get-SWPropertyValue $final 'Uninstall.DurationSeconds'
                DetectedAfterUninstall = Get-SWPropertyValue $final 'DetectedAfterUninstall'
                DetectionRule          = Get-SWPropertyValue $final 'DetectionRule'
                ObservedApp            = Get-SWPropertyValue $final 'ObservedApp'
                Leftovers              = @(Get-SWPropertyValue $final 'Leftovers')
                Retested               = $retested
                CorrectedDuringTest    = $correctedDuringTest
                RetestReason           = $retestReason
                Failures               = $failures
                RunPath                = Get-SWPropertyValue $final 'RunPath'
                Runs                   = $runs.ToArray()
            })
        $output.PSObject.TypeNames.Insert(0, 'Silentwrap.TestResult')
        $output
    }
}
