BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../Silentwrap/Silentwrap.psd1') -Force
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')

    $fixtures = Join-Path ([System.IO.Path]::GetTempPath()) ('silentwrap-tests-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $fixtures | Out-Null
    $installers = Join-Path $fixtures 'installers'
    New-Item -ItemType Directory -Path $installers | Out-Null

    function New-TestPackage {
        param([string]$Kind, [hashtable]$Set)
        $file = New-SWTestInstaller -Kind $Kind -Directory $installers
        $info = Get-SWInstallerInfo -Path $file.FullName
        foreach ($key in $Set.Keys) {
            $info.$key = $Set[$key]
        }
        $output = Join-Path $fixtures ('out-' + [guid]::NewGuid().ToString('N'))
        return New-SWPackage -InstallerInfo $info -OutputPath $output
    }
}

AfterAll {
    Remove-Item -LiteralPath $fixtures -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Module -Name Silentwrap -ErrorAction SilentlyContinue
}

Describe 'Test-SWPackage' {
    BeforeEach {
        Mock -ModuleName Silentwrap Invoke-SWAdtTemplate { New-SWTestPsadtTemplate -Destination $Destination -Name $Name }
        Mock -ModuleName Silentwrap Test-SWIsWindows { $true }
        Mock -ModuleName Silentwrap Test-SWSandboxAvailable { $null }
        Mock -ModuleName Silentwrap Test-SWIsElevated { $true }
        $previousDisposable = $env:SILENTWRAP_DISPOSABLE_MACHINE
        $env:SILENTWRAP_DISPOSABLE_MACHINE = $null
    }

    AfterEach {
        $env:SILENTWRAP_DISPOSABLE_MACHINE = $previousDisposable
    }

    Context 'Before it starts' {
        It 'refuses a folder that is not a Silentwrap package' {
            { Test-SWPackage -PackageRoot $fixtures -ErrorAction Stop } | Should -Throw '*not a Silentwrap package*'
        }

        It 'needs Windows' {
            Mock -ModuleName Silentwrap Test-SWIsWindows { $false }
            $package = New-TestPackage -Kind Nsis -Set @{ ProductName = 'App'; ProductVersion = '1.0' }

            { $package | Test-SWPackage -ErrorAction Stop } | Should -Throw '*needs Windows*'
        }

        It 'stops when Windows Sandbox cannot be used' {
            Mock -ModuleName Silentwrap Test-SWSandboxAvailable { 'Windows Sandbox is not turned on.' }
            Mock -ModuleName Silentwrap Invoke-SWTestRun { throw 'should not run' }
            $package = New-TestPackage -Kind Nsis -Set @{ ProductName = 'App'; ProductVersion = '1.0' }

            { $package | Test-SWPackage -ErrorAction Stop } | Should -Throw '*not turned on*'
        }

        It 'runs the Local host only on a machine marked as disposable' {
            Mock -ModuleName Silentwrap Invoke-SWTestRun { throw 'should not run' }
            $package = New-TestPackage -Kind Nsis -Set @{ ProductName = 'App'; ProductVersion = '1.0' }

            { $package | Test-SWPackage -TestHost Local -ErrorAction Stop } | Should -Throw '*SILENTWRAP_DISPOSABLE_MACHINE=1*'
        }

        It 'runs the Local host only as an administrator' {
            $env:SILENTWRAP_DISPOSABLE_MACHINE = '1'
            Mock -ModuleName Silentwrap Test-SWIsElevated { $false }
            Mock -ModuleName Silentwrap Invoke-SWTestRun { throw 'should not run' }
            $package = New-TestPackage -Kind Nsis -Set @{ ProductName = 'App'; ProductVersion = '1.0' }

            { $package | Test-SWPackage -TestHost Local -ErrorAction Stop } | Should -Throw '*administrator*'
        }
    }

    Context 'An MSI package' {
        It 'checks the ProductCode and saves the proven rule' {
            Mock -ModuleName Silentwrap Invoke-SWTestRun {
                New-SWTestRunResult -Rule ([pscustomobject]@{ Type = 'MsiProductCode'; ProductCode = '{11111111-2222-3333-4444-555555555555}' })
            }
            $package = New-TestPackage -Kind Msi -Set @{ ProductName = 'Contoso App'; ProductVersion = '1.0'; ProductCode = '{11111111-2222-3333-4444-555555555555}' }

            $result = $package | Test-SWPackage

            $result.Passed | Should -BeTrue
            $result.Retested | Should -BeFalse
            $result.PSObject.TypeNames | Should -Contain 'Silentwrap.TestResult'
            Should -Invoke -ModuleName Silentwrap Invoke-SWTestRun -Times 1 -Exactly -ParameterFilter {
                $Mode -eq 'Test' -and $TestHost -eq 'Sandbox' -and $DetectionRule.Type -eq 'MsiProductCode' -and $DetectionRule.ProductCode -eq '{11111111-2222-3333-4444-555555555555}' -and -not $CorrectUninstallName
            }
            $metadata = Get-Content -LiteralPath (Join-Path $package.Path 'silentwrap.json') -Raw | ConvertFrom-Json
            $metadata.DetectionRule.ProductCode | Should -Be '{11111111-2222-3333-4444-555555555555}'
            @($metadata.Tests).Count | Should -Be 1
            $metadata.Tests[0].Passed | Should -BeTrue
        }

        It 'does not save a rule when the test fails' {
            Mock -ModuleName Silentwrap Invoke-SWTestRun { New-SWTestRunResult -Passed $false -Failures @('Install ended with exit code 1603 (Failed).') }
            $package = New-TestPackage -Kind Msi -Set @{ ProductVersion = '1.0'; ProductCode = '{11111111-2222-3333-4444-555555555555}' }

            $result = $package | Test-SWPackage

            $result.Passed | Should -BeFalse
            $result.Failures | Should -Contain 'Install ended with exit code 1603 (Failed).'
            $metadata = Get-Content -LiteralPath (Join-Path $package.Path 'silentwrap.json') -Raw | ConvertFrom-Json
            $metadata.PSObject.Properties['DetectionRule'] | Should -BeNullOrEmpty
            $metadata.Tests[0].Passed | Should -BeFalse
        }
    }

    Context 'An EXE package' {
        It 'runs once when the app registers under the expected name' {
            Mock -ModuleName Silentwrap Invoke-SWTestRun { New-SWTestRunResult -ObservedName 'Contoso Editor' }
            $package = New-TestPackage -Kind Nsis -Set @{ ProductName = 'Contoso Editor'; ProductVersion = '1.0' }

            $result = $package | Test-SWPackage

            $result.Passed | Should -BeTrue
            $result.Retested | Should -BeFalse
            $result.DetectionRule.KeyPath | Should -Match 'Uninstall\\Contoso Editor$'
            $metadata = Get-Content -LiteralPath (Join-Path $package.Path 'silentwrap.json') -Raw | ConvertFrom-Json
            ($metadata.Warnings -join "`n") | Should -Not -Match 'not confirmed until the Sandbox test'
            $metadata.App.Registered.DisplayName | Should -Be 'Contoso Editor'
            $metadata.App.Registered.DisplayVersion | Should -Be '1.0'
            Should -Invoke -ModuleName Silentwrap Invoke-SWTestRun -Times 1 -Exactly -ParameterFilter { $null -eq $DetectionRule -and $ExpectedDisplayName -eq 'Contoso Editor' -and $CorrectUninstallName }
        }

        It 'accepts a correction made during the test, without testing again' {
            Mock -ModuleName Silentwrap Invoke-SWTestRun {
                $hash = Get-SWTestRenamedScriptHash -ScriptPath (Join-Path $Root 'Package/Invoke-AppDeployToolkit.ps1') -DisplayName 'Contoso Editor (64-bit)'
                New-SWTestRunResult -ObservedName 'Contoso Editor (64-bit)' -UninstallNameCorrection ([pscustomobject]@{ From = 'Contoso Editor'; To = 'Contoso Editor (64-bit)'; ScriptSha256 = $hash; Error = $null })
            }
            $package = New-TestPackage -Kind Nsis -Set @{ ProductName = 'Contoso Editor'; ProductVersion = '1.0' }

            $result = $package | Test-SWPackage

            $result.Passed | Should -BeTrue
            $result.Retested | Should -BeFalse
            $result.CorrectedDuringTest | Should -BeTrue
            $result.RetestReason | Should -Match "as 'Contoso Editor \(64-bit\)', not 'Contoso Editor'"
            @($result.Runs).Count | Should -Be 1
            Should -Invoke -ModuleName Silentwrap Invoke-SWTestRun -Times 1 -Exactly

            $scriptText = [System.IO.File]::ReadAllText($package.ScriptPath)
            (Get-SWTestCommandCall -ScriptText $scriptText -FunctionName 'Uninstall-ADTDeployment').Text |
                Should -Contain "Uninstall-ADTApplication -Name 'Contoso Editor (64-bit)' -NameMatch Exact -ApplicationType EXE -ArgumentList '/S' -WaitForChildProcesses"
            $metadata = Get-Content -LiteralPath (Join-Path $package.Path 'silentwrap.json') -Raw | ConvertFrom-Json
            $metadata.App.UninstallDisplayName | Should -Be 'Contoso Editor (64-bit)'
            $metadata.Tests[0].CorrectedDuringTest | Should -BeTrue
            $metadata.Tests[0].Retested | Should -BeFalse
        }

        It 'tests again when the package script differs from the one the test corrected (<Case>)' -ForEach @(
            @{ Case = 'different hash'; Hash = 'NOT-THE-SAME'; ErrorText = $null }
            @{ Case = 'correction failed'; Hash = $null; ErrorText = 'The rename helper was not copied next to the harness.' }
        ) {
            $correction = [pscustomobject]@{ From = 'Contoso Editor'; To = 'Contoso Editor (64-bit)'; ScriptSha256 = $Hash; Error = $ErrorText }
            Mock -ModuleName Silentwrap Invoke-SWTestRun -ParameterFilter { $null -eq $DetectionRule } {
                New-SWTestRunResult -ObservedName 'Contoso Editor (64-bit)' -UninstallNameCorrection $correction
            }
            Mock -ModuleName Silentwrap Invoke-SWTestRun -ParameterFilter { $null -ne $DetectionRule } {
                New-SWTestRunResult -ObservedName 'Contoso Editor (64-bit)'
            }
            $package = New-TestPackage -Kind Nsis -Set @{ ProductName = 'Contoso Editor'; ProductVersion = '1.0' }

            $result = $package | Test-SWPackage

            $result.Passed | Should -BeTrue
            $result.Retested | Should -BeTrue
            $result.CorrectedDuringTest | Should -BeFalse
            @($result.Runs).Count | Should -Be 2
        }

        It 'corrects the uninstall name and tests again when the app registers under another name' {
            Mock -ModuleName Silentwrap Invoke-SWTestRun -ParameterFilter { $null -eq $DetectionRule } {
                New-SWTestRunResult -Passed $false -ObservedName 'Contoso Editor (64-bit)' -DetectedAfterUninstall $true -Failures @('The detection rule still finds the app after uninstall.')
            }
            Mock -ModuleName Silentwrap Invoke-SWTestRun -ParameterFilter { $null -ne $DetectionRule } {
                New-SWTestRunResult -ObservedName 'Contoso Editor (64-bit)'
            }
            $package = New-TestPackage -Kind Nsis -Set @{ ProductName = 'Contoso Editor'; ProductVersion = '1.0' }

            $result = $package | Test-SWPackage

            $result.Passed | Should -BeTrue
            $result.Retested | Should -BeTrue
            $result.RetestReason | Should -Match "registered in Add or Remove Programs as 'Contoso Editor \(64-bit\)', not 'Contoso Editor'"
            @($result.Runs).Count | Should -Be 2
            Should -Invoke -ModuleName Silentwrap Invoke-SWTestRun -Times 1 -Exactly -ParameterFilter {
                $Mode -eq 'Test' -and $DetectionRule.KeyPath -like '*\Contoso Editor (64-bit)' -and $ExpectedDisplayName -eq 'Contoso Editor (64-bit)'
            }

            $scriptText = [System.IO.File]::ReadAllText($package.ScriptPath)
            (Get-SWTestCommandCall -ScriptText $scriptText -FunctionName 'Uninstall-ADTDeployment').Text |
                Should -Contain "Uninstall-ADTApplication -Name 'Contoso Editor (64-bit)' -NameMatch Exact -ApplicationType EXE -ArgumentList '/S' -WaitForChildProcesses"
            $metadata = Get-Content -LiteralPath (Join-Path $package.Path 'silentwrap.json') -Raw | ConvertFrom-Json
            $metadata.App.UninstallDisplayName | Should -Be 'Contoso Editor (64-bit)'
            $metadata.Deployment.Uninstall | Should -Contain "Uninstall-ADTApplication -Name 'Contoso Editor (64-bit)' -NameMatch Exact -ApplicationType EXE -ArgumentList '/S' -WaitForChildProcesses"
            ($metadata.Warnings -join "`n") | Should -Not -Match 'not confirmed until the Sandbox test'
        }

        It 'on the Local host, removes the leftover app before testing again' {
            $env:SILENTWRAP_DISPOSABLE_MACHINE = '1'
            Mock -ModuleName Silentwrap Invoke-SWTestRun -ParameterFilter { $Mode -eq 'Test' -and $null -eq $DetectionRule } {
                New-SWTestRunResult -Passed $false -ObservedName 'Contoso Editor (64-bit)' -DetectedAfterUninstall $true
            }
            Mock -ModuleName Silentwrap Invoke-SWTestRun -ParameterFilter { $Mode -eq 'Uninstall' } { New-SWTestRunResult -Mode Uninstall -ObservedName 'Contoso Editor (64-bit)' }
            Mock -ModuleName Silentwrap Invoke-SWTestRun -ParameterFilter { $Mode -eq 'Test' -and $null -ne $DetectionRule } { New-SWTestRunResult -ObservedName 'Contoso Editor (64-bit)' }
            $package = New-TestPackage -Kind Nsis -Set @{ ProductName = 'Contoso Editor'; ProductVersion = '1.0' }

            $result = $package | Test-SWPackage -TestHost Local

            $result.Passed | Should -BeTrue
            @($result.Runs).Mode | Should -Be @('Test', 'Uninstall', 'Test')
            Should -Invoke -ModuleName Silentwrap Invoke-SWTestRun -Times 1 -Exactly -ParameterFilter { $Mode -eq 'Uninstall' -and $TestHost -eq 'Local' }
        }

        It 'with -NoRetest, fails and names the registered app' {
            Mock -ModuleName Silentwrap Invoke-SWTestRun { New-SWTestRunResult -ObservedName 'Contoso Editor (64-bit)' }
            $package = New-TestPackage -Kind Nsis -Set @{ ProductName = 'Contoso Editor'; ProductVersion = '1.0' }

            $result = $package | Test-SWPackage -NoRetest

            $result.Passed | Should -BeFalse
            $result.Retested | Should -BeFalse
            ($result.Failures -join "`n") | Should -Match "as 'Contoso Editor \(64-bit\)'"
            Should -Invoke -ModuleName Silentwrap Invoke-SWTestRun -Times 1 -Exactly -ParameterFilter { -not $CorrectUninstallName }
        }
    }
}

Describe 'Test host helpers' {
    Context 'ConvertTo-SWSandboxXml' {
        BeforeAll {
            $xmlText = InModuleScope Silentwrap {
                ConvertTo-SWSandboxXml -PackagePath 'C:\Out\R&D App_1.0\Package' -HarnessPath 'C:\Out\run\harness' -ResultsPath 'C:\Out\run\results' -MemoryInMB 6144
            }
            $xml = [xml]$xmlText
        }

        It 'maps the package and harness read-only and the results writable' {
            $folders = @($xml.Configuration.MappedFolders.MappedFolder)
            $folders.Count | Should -Be 3
            ($folders | Where-Object { $_.SandboxFolder -eq 'C:\Silentwrap\Package' }).ReadOnly | Should -Be 'true'
            ($folders | Where-Object { $_.SandboxFolder -eq 'C:\Silentwrap\Harness' }).ReadOnly | Should -Be 'true'
            ($folders | Where-Object { $_.SandboxFolder -eq 'C:\Silentwrap\Results' }).ReadOnly | Should -Be 'false'
        }

        It 'escapes host paths' {
            ($xml.Configuration.MappedFolders.MappedFolder | Where-Object { $_.SandboxFolder -eq 'C:\Silentwrap\Package' }).HostFolder | Should -Be 'C:\Out\R&D App_1.0\Package'
            $xmlText | Should -Match 'R&amp;D'
        }

        It 'turns off networking and redirection by default' {
            $xml.Configuration.Networking | Should -Be 'Disable'
            $xml.Configuration.ClipboardRedirection | Should -Be 'Disable'
            $xml.Configuration.PrinterRedirection | Should -Be 'Disable'
            $xml.Configuration.VGpu | Should -Be 'Disable'
            $xml.Configuration.MemoryInMB | Should -Be '6144'
        }

        It 'starts the harness at logon' {
            $xml.Configuration.LogonCommand.Command | Should -Be 'powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File C:\Silentwrap\Harness\Invoke-SWHarness.ps1 -ConfigPath C:\Silentwrap\Harness\harness.json -Mode Test'
        }

        It 'turns on networking only when asked' {
            $withNetwork = [xml](InModuleScope Silentwrap { ConvertTo-SWSandboxXml -PackagePath 'C:\p' -HarnessPath 'C:\h' -ResultsPath 'C:\r' -AllowNetwork })
            $withNetwork.Configuration.Networking | Should -Be 'Enable'
        }
    }

    Context 'ConvertTo-SWRenamedUninstall' {
        BeforeAll {
            $script = @(
                'function Install-ADTDeployment { Start-ADTProcess -FilePath a.exe }'
                'function Uninstall-ADTDeployment {'
                "    Uninstall-ADTApplication -Name 'Old Name' -NameMatch Exact -ApplicationType EXE -ArgumentList '/S' -WaitForChildProcesses"
                '}'
            ) -join "`r`n"
        }

        It 'changes only the -Name value' {
            $result = InModuleScope Silentwrap -Parameters @{ Text = $script } { ConvertTo-SWRenamedUninstall -ScriptText $Text -DisplayName 'New Name (64-bit)' }

            $result | Should -BeExactly $script.Replace("'Old Name'", "'New Name (64-bit)'")
        }

        It 'quotes a hostile name' {
            $result = InModuleScope Silentwrap -Parameters @{ Text = $script } { ConvertTo-SWRenamedUninstall -ScriptText $Text -DisplayName "x'; Start-Process calc; '" }

            (Get-SWTestCommandCall -ScriptText $result).Name | Should -Not -Contain 'Start-Process'
        }

        It 'stops when there is no Uninstall-ADTApplication call' {
            { InModuleScope Silentwrap { ConvertTo-SWRenamedUninstall -ScriptText 'function Uninstall-ADTDeployment { }' -DisplayName 'x' } } | Should -Throw '*has 0*'
        }
    }

    Context 'Wait-SWTestResult' {
        BeforeEach {
            $results = Join-Path $fixtures ('results-' + [guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $results | Out-Null
        }

        It 'returns Finished when result.json exists' {
            Set-Content -LiteralPath (Join-Path $results 'result.json') -Value '{}'

            InModuleScope Silentwrap -Parameters @{ Results = $results } { Wait-SWTestResult -ResultsPath $Results -TimeoutSeconds 5 -IsRunning { $true } -PollSeconds 0 } | Should -Be 'Finished'
        }

        It 'returns Stopped when the host stops without a result' {
            InModuleScope Silentwrap -Parameters @{ Results = $results } { Wait-SWTestResult -ResultsPath $Results -TimeoutSeconds 30 -IsRunning { $false } -PollSeconds 0 } | Should -Be 'Stopped'
        }

        It 'returns TimedOut when the time limit passes' {
            InModuleScope Silentwrap -Parameters @{ Results = $results } { Wait-SWTestResult -ResultsPath $Results -TimeoutSeconds 1 -IsRunning { $true } -PollSeconds 0.2 } | Should -Be 'TimedOut'
        }
    }

    Context 'Invoke-SWTestRun with the Sandbox host' {
        BeforeEach {
            $root = Join-Path $fixtures ('root-' + [guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path (Join-Path $root 'Package') -Force | Out-Null
            Mock -ModuleName Silentwrap Stop-SWSandboxProcess { }
            Mock -ModuleName Silentwrap Get-SWSandboxProcess { @() }
        }

        It 'writes the run folder, starts the Sandbox and returns the harness result' {
            Mock -ModuleName Silentwrap Start-SWSandboxProcess {
                # Stand in for the harness inside the Sandbox.
                $resultsPath = Join-Path (Split-Path $WsbPath -Parent) 'results'
                Set-Content -LiteralPath (Join-Path $resultsPath 'result.json') -Value '{"Mode":"Test","Passed":true,"Failures":[]}'
            }

            $result = InModuleScope Silentwrap -Parameters @{ Root = $root } { Invoke-SWTestRun -Root $Root -TestHost Sandbox -ExpectedDisplayName 'App' -PollSeconds 0 }

            $result.Passed | Should -BeTrue
            $result.TestHost | Should -Be 'Sandbox'
            Test-Path -LiteralPath (Join-Path $result.RunPath 'silentwrap.wsb') | Should -BeTrue
            Test-Path -LiteralPath (Join-Path $result.RunPath 'harness/Invoke-SWHarness.ps1') | Should -BeTrue
            $config = Get-Content -LiteralPath (Join-Path $result.RunPath 'harness/harness.json') -Raw | ConvertFrom-Json
            $config.PackagePath | Should -Be 'C:\Silentwrap\Package'
            $config.ResultsPath | Should -Be 'C:\Silentwrap\Results'
            $config.ExpectedDisplayName | Should -Be 'App'
            $config.InstallTimeoutSeconds | Should -Be 1800
            Should -Invoke -ModuleName Silentwrap Stop-SWSandboxProcess -Times 1 -Exactly
        }

        It 'returns a failed result with the last step when the Sandbox closes early' {
            Mock -ModuleName Silentwrap Start-SWSandboxProcess {
                $resultsPath = Join-Path (Split-Path $WsbPath -Parent) 'results'
                Set-Content -LiteralPath (Join-Path $resultsPath 'progress.json') -Value '{"Step":"Install","Message":"Installing."}'
            }
            Mock -ModuleName Silentwrap Wait-SWTestResult { 'Stopped' }

            $result = InModuleScope Silentwrap -Parameters @{ Root = $root } { Invoke-SWTestRun -Root $Root -TestHost Sandbox -PollSeconds 0 }

            $result.Passed | Should -BeFalse
            $result.Failures[0] | Should -Match "stopped before the harness wrote its result. The last step was 'Install'"
            Should -Invoke -ModuleName Silentwrap Stop-SWSandboxProcess -Times 1 -Exactly
        }

        It 'returns a failed result on a time-out' {
            Mock -ModuleName Silentwrap Start-SWSandboxProcess { }
            Mock -ModuleName Silentwrap Wait-SWTestResult { 'TimedOut' }

            $result = InModuleScope Silentwrap -Parameters @{ Root = $root } { Invoke-SWTestRun -Root $Root -TestHost Sandbox -TimeoutMinutes 10 -PollSeconds 0 }

            $result.Failures[0] | Should -Match 'did not finish within 25 minutes'
        }
    }
}
