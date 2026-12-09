BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../Silentwrap/Silentwrap.psd1') -Force
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')

    $fixtures = Join-Path ([System.IO.Path]::GetTempPath()) ('silentwrap-tests-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $fixtures | Out-Null
}

AfterAll {
    Remove-Item -LiteralPath $fixtures -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Module -Name Silentwrap -ErrorAction SilentlyContinue
}

Describe 'Invoke-Silentwrap' {
    BeforeEach {
        # Everything runs for real except PSADT itself, the test host and IntuneWinAppUtil.
        Mock -ModuleName Silentwrap Invoke-SWAdtTemplate { New-SWTestPsadtTemplate -Destination $Destination -Name $Name }
        Mock -ModuleName Silentwrap Test-SWIsWindows { $true }
        Mock -ModuleName Silentwrap Test-SWSandboxAvailable { $null }
        Mock -ModuleName Silentwrap Get-SWIntuneWinAppUtil { 'C:\cache\IntuneWinAppUtil.exe' }
        Mock -ModuleName Silentwrap Invoke-SWIntuneWinAppUtil {
            Set-Content -LiteralPath (Join-Path $OutputFolder 'Invoke-AppDeployToolkit.intunewin') -Value 'x'
            Set-Content -LiteralPath $LogPath -Value ''
            0
        }
        $installers = Join-Path $fixtures ('installers-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $installers | Out-Null
        $output = Join-Path $fixtures ('out-' + [guid]::NewGuid().ToString('N'))
    }

    It 'runs every step for an installer that passes its test' {
        Mock -ModuleName Silentwrap Invoke-SWTestRun { New-SWTestRunResult -ObservedName 'Contoso Editor (64-bit)' -DisplayVersion '3.2.1.0' -Publisher 'Contoso Software' }
        $file = New-SWTestInstaller -Kind Nsis -Directory $installers

        $result = Invoke-Silentwrap -Path $file.FullName -OutputPath $output -AppName 'Contoso Editor' -AppVersion '3.2.1'

        $result.Passed | Should -BeTrue
        $result.PSObject.TypeNames | Should -Contain 'Silentwrap.Result'
        $result.InstallerType | Should -Be 'Nsis'
        $result.AppName | Should -Be 'Contoso Editor'
        $result.AppVersion | Should -Be '3.2.1.0'
        $result.Test.Retested | Should -BeTrue
        Test-Path -LiteralPath $result.IntuneWinPath | Should -BeTrue
        Test-Path -LiteralPath $result.ReportPath | Should -BeTrue
        Test-Path -LiteralPath $result.IntuneJsonPath | Should -BeTrue
        $result.IntuneApp.installCommandLine | Should -Be 'Invoke-AppDeployToolkit.exe -DeploymentType Install -DeployMode Silent'
        $result.IntuneApp.publisher | Should -Be 'Contoso Software'
    }

    It 'writes one status line per step to the information stream, not the pipeline' {
        Mock -ModuleName Silentwrap Invoke-SWTestRun { New-SWTestRunResult -ObservedName 'Contoso Editor' }
        $file = New-SWTestInstaller -Kind Nsis -Directory $installers

        $result = @(Invoke-Silentwrap -Path $file.FullName -OutputPath $output -AppName 'Contoso Editor' -AppVersion '3.2.1' -InformationVariable lines 6>$null)

        $result.Count | Should -Be 1
        $text = @($lines | ForEach-Object { [string]$_.MessageData }) -join "`n"
        foreach ($step in '[1/5] Identify', '[2/5] Package', '[3/5] Test', '[4/5] Build', '[5/5] Report') {
            $text | Should -Match ([regex]::Escape($step))
        }
        $text | Should -Match 'Nsis installer, High confidence'
        $text | Should -Match 'PASSED  Contoso Editor'
    }

    It 'writes no status lines with -Quiet' {
        Mock -ModuleName Silentwrap Invoke-SWTestRun { New-SWTestRunResult -ObservedName 'Contoso Editor' }
        $file = New-SWTestInstaller -Kind Nsis -Directory $installers

        $result = Invoke-Silentwrap -Path $file.FullName -OutputPath $output -AppName 'Contoso Editor' -AppVersion '3.2.1' -Quiet -InformationVariable lines

        $result.Passed | Should -BeTrue
        @($lines).Count | Should -Be 0
    }

    It 'stops before packaging an installer it does not recognise' {
        Mock -ModuleName Silentwrap New-SWPackage { throw 'should not run' }
        $file = New-SWTestInstaller -Kind PlainExe -Directory $installers

        { Invoke-Silentwrap -Path $file.FullName -OutputPath $output -ErrorAction Stop } | Should -Throw '*does not guess silent switches*'
        Test-Path -LiteralPath $output | Should -BeFalse
    }

    It 'writes the report but builds nothing when the test fails' {
        Mock -ModuleName Silentwrap Invoke-SWTestRun { New-SWTestRunResult -ObservedName 'Contoso Editor' -Passed $false -Failures @('Install ended with exit code 1603 (Failed).') }
        $file = New-SWTestInstaller -Kind Nsis -Directory $installers

        $result = Invoke-Silentwrap -Path $file.FullName -OutputPath $output -AppName 'Contoso Editor' -AppVersion '1.0' -WarningVariable warnings -WarningAction SilentlyContinue

        $result.Passed | Should -BeFalse
        $result.IntuneWinPath | Should -BeNullOrEmpty
        $result.IntuneJsonPath | Should -BeNullOrEmpty
        $result.Failures | Should -Contain 'Install ended with exit code 1603 (Failed).'
        Get-Content -LiteralPath $result.ReportPath -Raw | Should -Match '\*\*Result: Failed\.\*\*'
        ($warnings -join ' ') | Should -Match 'no .intunewin file was built'
        Should -Invoke -ModuleName Silentwrap Invoke-SWIntuneWinAppUtil -Times 0 -Exactly
    }

    It 'passes the test host and time limit on' {
        $env:SILENTWRAP_DISPOSABLE_MACHINE = '1'
        Mock -ModuleName Silentwrap Test-SWIsElevated { $true }
        Mock -ModuleName Silentwrap Invoke-SWTestRun { New-SWTestRunResult -ObservedName 'Contoso Editor' }
        $file = New-SWTestInstaller -Kind Nsis -Directory $installers
        try {
            Invoke-Silentwrap -Path $file.FullName -OutputPath $output -AppName 'Contoso Editor' -AppVersion '1.0' -TestHost Local -TimeoutMinutes 7 | Out-Null
        }
        finally {
            $env:SILENTWRAP_DISPOSABLE_MACHINE = $null
        }

        Should -Invoke -ModuleName Silentwrap Invoke-SWTestRun -ParameterFilter { $TestHost -eq 'Local' -and $TimeoutMinutes -eq 7 }
    }
}
