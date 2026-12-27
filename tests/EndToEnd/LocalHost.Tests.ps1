# End-to-end proof of real installers with the Local test host.
#
# These tests really install and uninstall apps, so they only run on a
# throwaway machine marked with SILENTWRAP_DISPOSABLE_MACHINE=1 (the GitHub
# Actions Windows runner). The Sandbox test host runs the same harness; it
# cannot be used on GitHub's runners, so it is tested on a Windows PC.

BeforeDiscovery {
    $canRun = ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT) -and ($env:SILENTWRAP_DISPOSABLE_MACHINE -eq '1')
    $installers = @((Import-PowerShellDataFile -LiteralPath (Join-Path $PSScriptRoot '../Integration/RealInstallers.psd1')).Installers |
            Where-Object { $_.EndToEnd })
}

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../Silentwrap/Silentwrap.psd1') -Force
    . (Join-Path $PSScriptRoot '../Integration/IntegrationHelpers.ps1')

    $previousHome = $env:SILENTWRAP_HOME
    $env:SILENTWRAP_HOME = Join-Path $script:TestInstallerCache 'silentwrap-home'
    & (Join-Path $PSScriptRoot '../../build/Save-IntuneTool.ps1') -SilentwrapHome $env:SILENTWRAP_HOME
    $output = $env:SILENTWRAP_E2E_OUTPUT
    if (-not $output) {
        $output = Join-Path ([System.IO.Path]::GetTempPath()) 'silentwrap-e2e'
    }
    New-Item -ItemType Directory -Path $output -Force | Out-Null
}

AfterAll {
    $env:SILENTWRAP_HOME = $previousHome
    Remove-Module -Name Silentwrap -ErrorAction SilentlyContinue
}

Describe 'Proving real installers on a disposable machine' -Tag 'EndToEnd' {
    Context '<Name>' -ForEach $installers -Skip:(-not $canRun) {
        BeforeAll {
            $path = Get-TestInstaller -Installer @{ Url = $Url; Sha256 = $Sha256 }
            # The one command from the README, with the Local test host instead of Windows Sandbox.
            $run = Invoke-Silentwrap -Path $path -OutputPath $output -TestHost Local -TimeoutMinutes 15 -Force -Verbose -WarningAction SilentlyContinue
            $result = $run.Test
            $intuneWin = $run.IntuneWin
            $report = [pscustomobject]@{ Passed = $run.Passed; ReportPath = $run.ReportPath; IntuneJsonPath = $run.IntuneJsonPath }
        }

        It 'passes the whole test' {
            $result.Passed | Should -BeTrue -Because ('the failures were: ' + ($result.Failures -join ' | '))
        }

        It 'installs and uninstalls with a success exit code' {
            $result.InstallOutcome | Should -BeIn @('Success', 'SuccessRebootRequired')
            $result.UninstallOutcome | Should -BeIn @('Success', 'SuccessRebootRequired')
        }

        It 'detects the app after install and not after uninstall' {
            $result.DetectedAfterInstall | Should -BeTrue
            $result.DetectedAfterUninstall | Should -BeFalse
        }

        It 'uses the right kind of detection rule for <ExpectedType>' {
            $expected = 'Registry'
            if ($ExpectedType -eq 'Msi') {
                $expected = 'MsiProductCode'
            }
            $result.DetectionRule.Type | Should -Be $expected
        }

        It 'leaves no entries in Add or Remove Programs' {
            @($result.Leftovers | Where-Object { $_ }) | ForEach-Object { $_.DisplayName } | Should -BeNullOrEmpty
        }

        It 'builds a .intunewin with Invoke-AppDeployToolkit.exe as the setup file' {
            Test-Path -LiteralPath $intuneWin.IntuneWinPath | Should -BeTrue
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $zip = [System.IO.Compression.ZipFile]::OpenRead($intuneWin.IntuneWinPath)
            try {
                $entry = $zip.Entries | Where-Object { $_.FullName -eq 'IntuneWinPackage/Metadata/Detection.xml' }
                $entry | Should -Not -BeNullOrEmpty
                $reader = New-Object System.IO.StreamReader($entry.Open())
                try {
                    $detection = [xml]$reader.ReadToEnd()
                }
                finally {
                    $reader.Dispose()
                }
                $detection.ApplicationInfo.SetupFile | Should -Be 'Invoke-AppDeployToolkit.exe'
            }
            finally {
                $zip.Dispose()
            }
        }

        It 'writes a passed report and the Intune settings' {
            $report.Passed | Should -BeTrue
            Get-Content -LiteralPath $report.ReportPath -Raw | Should -Match '\*\*Result: Passed\.\*\* Tested on a disposable machine'
            $intune = Get-Content -LiteralPath $report.IntuneJsonPath -Raw | ConvertFrom-Json
            $intune.win32LobApp.fileName | Should -Be (Split-Path $intuneWin.IntuneWinPath -Leaf)
            $expected = '#microsoft.graph.win32LobAppRegistryRule'
            if ($ExpectedType -eq 'Msi') {
                $expected = '#microsoft.graph.win32LobAppProductCodeRule'
            }
            @($intune.win32LobApp.rules)[0].'@odata.type' | Should -Be $expected
        }

        It 'gives the Intune settings with the version the app registered' {
            $run.IntuneApp.displayVersion | Should -Be $result.ObservedApp.DisplayVersion
            $run.IntuneApp.installCommandLine | Should -Be 'Invoke-AppDeployToolkit.exe -DeploymentType Install -DeployMode Silent'
        }

        It 'prints the result for the CI log' {
            $run | Format-List -Property Passed, AppName, AppVersion, InstallerType, IntuneWinPath, ReportPath | Out-String | Write-Host
            $result | Format-List -Property Passed, InstallExitCode, InstallSeconds, UninstallExitCode, UninstallSeconds, Retested, RetestReason, Failures | Out-String | Write-Host
            'Detection rule: ' + ($result.DetectionRule | ConvertTo-Json -Compress) | Write-Host
            'Observed app:   ' + ($result.ObservedApp | Select-Object DisplayName, DisplayVersion, Publisher, KeyName, View | ConvertTo-Json -Compress) | Write-Host
        }
    }
}
