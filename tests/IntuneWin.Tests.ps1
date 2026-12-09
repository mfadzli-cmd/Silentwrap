BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../Silentwrap/Silentwrap.psd1') -Force
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')

    # PowerShell on macOS and Linux has no Get-AuthenticodeSignature. Pester can only
    # mock a command that exists, so give it a stand-in there.
    if (-not (Get-Command -Name Get-AuthenticodeSignature -ErrorAction SilentlyContinue)) {
        function global:Get-AuthenticodeSignature {
            param([string]$FilePath)
            throw 'Get-AuthenticodeSignature is only available on Windows.'
        }
    }

    $fixtures = Join-Path ([System.IO.Path]::GetTempPath()) ('silentwrap-tests-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $fixtures | Out-Null
    $installers = Join-Path $fixtures 'installers'
    New-Item -ItemType Directory -Path $installers | Out-Null

    # Makes a package with the stand-in template and records a test result for it.
    function New-TestedPackage {
        param([string]$Kind = 'Nsis', [bool]$Passed = $true, [string]$Name = 'Contoso Editor', [string]$RegisteredVersion = '2.4.1', [string]$RegisteredPublisher = 'Contoso Ltd')
        $file = New-SWTestInstaller -Kind $Kind -Directory $installers
        $info = Get-SWInstallerInfo -Path $file.FullName
        $info.ProductName = $Name
        $info.Publisher = 'Contoso Ltd'
        $info.ProductVersion = '2.4.1'
        if ($Kind -eq 'Msi') {
            $info.ProductCode = '{11111111-2222-3333-4444-555555555555}'
        }
        $package = New-SWPackage -InstallerInfo $info -OutputPath (Join-Path $fixtures ('out-' + [guid]::NewGuid().ToString('N')))

        $runPath = Join-Path $package.Path 'Tests/run-1'
        $rule = $null
        if ($Kind -eq 'Msi') {
            $rule = [pscustomobject]@{ Type = 'MsiProductCode'; ProductCode = '{11111111-2222-3333-4444-555555555555}' }
        }
        $failures = @()
        if (-not $Passed) {
            $failures = @('Install ended with exit code 1603 (Failed).')
        }
        $run = New-SWTestRunResult -ObservedName $Name -Passed $Passed -Rule $rule -Failures $failures -RunPath $runPath -DisplayVersion $RegisteredVersion -Publisher $RegisteredPublisher
        New-Item -ItemType Directory -Path (Join-Path $runPath 'results/logs') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $runPath 'results/logs/PSAppDeployToolkit_Install.log') -Value 'log'
        [System.IO.File]::WriteAllText((Join-Path $runPath 'results/result.json'), ($run | ConvertTo-Json -Depth 6))

        Mock -ModuleName Silentwrap Invoke-SWTestRun { $run }.GetNewClosure()
        Mock -ModuleName Silentwrap Test-SWIsWindows { $true }
        Mock -ModuleName Silentwrap Test-SWSandboxAvailable { $null }
        $package | Test-SWPackage | Out-Null
        return $package
    }

    function Read-Metadata {
        param($Package)
        Get-Content -LiteralPath (Join-Path $Package.Path 'silentwrap.json') -Raw | ConvertFrom-Json
    }
}

AfterAll {
    Remove-Item -LiteralPath $fixtures -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Module -Name Silentwrap -ErrorAction SilentlyContinue
}

Describe 'Get-SWFolderHash' {
    BeforeEach {
        $folder = Join-Path $fixtures ('hash-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path (Join-Path $folder 'sub') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $folder 'a.txt') -Value 'a'
        Set-Content -LiteralPath (Join-Path $folder 'sub/b.txt') -Value 'b'
        $before = InModuleScope Silentwrap -Parameters @{ Folder = $folder } { Get-SWFolderHash -Path $Folder }
    }

    It 'is the same for the same content' {
        InModuleScope Silentwrap -Parameters @{ Folder = $folder } { Get-SWFolderHash -Path $Folder } | Should -Be $before
    }

    It 'changes when <Change>' -ForEach @(
        @{ Change = 'a file changes'; Action = { param($f) Set-Content -LiteralPath (Join-Path $f 'a.txt') -Value 'changed' } }
        @{ Change = 'a file is added'; Action = { param($f) Set-Content -LiteralPath (Join-Path $f 'c.txt') -Value 'c' } }
        @{ Change = 'a file is removed'; Action = { param($f) Remove-Item -LiteralPath (Join-Path $f 'sub/b.txt') } }
        @{ Change = 'a file is renamed'; Action = { param($f) Rename-Item -LiteralPath (Join-Path $f 'a.txt') -NewName 'z.txt' } }
    ) {
        & $Action $folder

        InModuleScope Silentwrap -Parameters @{ Folder = $folder } { Get-SWFolderHash -Path $Folder } | Should -Not -Be $before
    }
}

Describe 'Test-SWMicrosoftSignature' {
    It 'accepts a valid signature from the expected organisation' {
        Mock -ModuleName Silentwrap Get-AuthenticodeSignature {
            [pscustomobject]@{ Status = [System.Management.Automation.SignatureStatus]::Valid; StatusMessage = 'Signature verified.'; SignerCertificate = [pscustomobject]@{ Subject = 'CN=Microsoft Corporation, O=Microsoft Corporation, L=Redmond, S=Washington, C=US' } }
        }

        InModuleScope Silentwrap { Test-SWMicrosoftSignature -Path 'x.exe' -Signer 'Microsoft Corporation' } | Should -BeNullOrEmpty
    }

    It 'refuses <Case>' -ForEach @(
        @{ Case = 'an unsigned file'; Status = 'NotSigned'; Subject = $null; Reason = 'not valid' }
        @{ Case = 'a changed file'; Status = 'HashMismatch'; Subject = 'CN=Microsoft Corporation, O=Microsoft Corporation'; Reason = 'HashMismatch' }
        @{ Case = 'another publisher'; Status = 'Valid'; Subject = 'CN=Contoso, O=Contoso Ltd'; Reason = "signed by 'CN=Contoso, O=Contoso Ltd'" }
        @{ Case = 'a look-alike name'; Status = 'Valid'; Subject = 'CN=Microsoft Corporation, O=Microsoft Corporation Fake'; Reason = 'not by Microsoft Corporation' }
    ) {
        Mock -ModuleName Silentwrap Get-AuthenticodeSignature {
            [pscustomobject]@{ Status = [System.Management.Automation.SignatureStatus]$Status; StatusMessage = 'x'; SignerCertificate = [pscustomobject]@{ Subject = $Subject } }
        }.GetNewClosure()

        InModuleScope Silentwrap { Test-SWMicrosoftSignature -Path 'x.exe' -Signer 'Microsoft Corporation' } | Should -Match $Reason
    }
}

Describe 'Get-SWIntuneWinAppUtil' {
    BeforeAll {
        # Pin the hash of a small stand-in file instead of the real tool.
        $goodBytes = [System.Text.Encoding]::ASCII.GetBytes('stand-in for IntuneWinAppUtil.exe')
        $goodHash = ([System.BitConverter]::ToString([System.Security.Cryptography.SHA256]::Create().ComputeHash($goodBytes))).Replace('-', '')
        $realPin = InModuleScope Silentwrap { $script:SWDependencies.IntuneWinAppUtil.Sha256 }
        # The download mock copies this file; an environment variable reaches it from the mock.
        $env:SILENTWRAP_TEST_GOOD_TOOL = Join-Path $fixtures 'good-tool.exe'
        [System.IO.File]::WriteAllBytes($env:SILENTWRAP_TEST_GOOD_TOOL, $goodBytes)
        InModuleScope Silentwrap -Parameters @{ Hash = $goodHash } { $script:SWDependencies.IntuneWinAppUtil.Sha256 = $Hash }
    }

    AfterAll {
        InModuleScope Silentwrap -Parameters @{ Hash = $realPin } { $script:SWDependencies.IntuneWinAppUtil.Sha256 = $Hash }
        $env:SILENTWRAP_TEST_GOOD_TOOL = $null
    }

    BeforeEach {
        $previousHome = $env:SILENTWRAP_HOME
        $env:SILENTWRAP_HOME = Join-Path $fixtures ('home-' + [guid]::NewGuid().ToString('N'))
        $toolPath = Join-Path $env:SILENTWRAP_HOME 'Tools/IntuneWinAppUtil/1.8.7/IntuneWinAppUtil.exe'
        Mock -ModuleName Silentwrap Test-SWMicrosoftSignature { $null }
        Mock -ModuleName Silentwrap Invoke-WebRequest { Copy-Item -LiteralPath $env:SILENTWRAP_TEST_GOOD_TOOL -Destination $OutFile }
    }

    AfterEach {
        $env:SILENTWRAP_HOME = $previousHome
    }

    It 'downloads the pinned version from Microsoft and keeps it in the cache' {
        $path = InModuleScope Silentwrap { Get-SWIntuneWinAppUtil }

        $path | Should -Be $toolPath
        Should -Invoke -ModuleName Silentwrap Invoke-WebRequest -Times 1 -Exactly -ParameterFilter {
            $Uri -eq 'https://raw.githubusercontent.com/microsoft/Microsoft-Win32-Content-Prep-Tool/1d6cfcbdf8c28edc596337031f74df951f38f718/IntuneWinAppUtil.exe'
        }
        Should -Invoke -ModuleName Silentwrap Test-SWMicrosoftSignature -ParameterFilter { $Signer -eq 'Microsoft Corporation' }
    }

    It 'uses a good cached copy without downloading, but still checks it' {
        New-Item -ItemType Directory -Path (Split-Path $toolPath) -Force | Out-Null
        [System.IO.File]::WriteAllBytes($toolPath, $goodBytes)

        InModuleScope Silentwrap { Get-SWIntuneWinAppUtil } | Should -Be $toolPath

        Should -Invoke -ModuleName Silentwrap Invoke-WebRequest -Times 0 -Exactly
        Should -Invoke -ModuleName Silentwrap Test-SWMicrosoftSignature -Times 1 -Exactly
    }

    It 'replaces a cached copy that was changed' {
        New-Item -ItemType Directory -Path (Split-Path $toolPath) -Force | Out-Null
        [System.IO.File]::WriteAllBytes($toolPath, [System.Text.Encoding]::ASCII.GetBytes('tampered'))

        InModuleScope Silentwrap { Get-SWIntuneWinAppUtil } 3>$null | Should -Be $toolPath

        Should -Invoke -ModuleName Silentwrap Invoke-WebRequest -Times 1 -Exactly
        [System.IO.File]::ReadAllBytes($toolPath) | Should -Be $goodBytes
    }

    It 'deletes a download with the wrong hash and stops' {
        Mock -ModuleName Silentwrap Invoke-WebRequest { [System.IO.File]::WriteAllBytes($OutFile, [byte[]](1, 2, 3)) }

        { InModuleScope Silentwrap { Get-SWIntuneWinAppUtil } } | Should -Throw '*was deleted and not used, because its SHA256 is*'
        @(Get-ChildItem -LiteralPath (Split-Path $toolPath) -File).Count | Should -Be 0
    }

    It 'deletes a download without a valid Microsoft signature and stops' {
        Mock -ModuleName Silentwrap Test-SWMicrosoftSignature { "it is signed by 'CN=Contoso', not by Microsoft Corporation" }

        { InModuleScope Silentwrap { Get-SWIntuneWinAppUtil } } | Should -Throw '*not by Microsoft Corporation*'
        @(Get-ChildItem -LiteralPath (Split-Path $toolPath) -File).Count | Should -Be 0
    }
}

Describe 'New-SWIntuneWin' {
    BeforeEach {
        Mock -ModuleName Silentwrap Invoke-SWAdtTemplate { New-SWTestPsadtTemplate -Destination $Destination -Name $Name }
        Mock -ModuleName Silentwrap Test-SWIsWindows { $true }
        Mock -ModuleName Silentwrap Get-SWIntuneWinAppUtil { 'C:\cache\IntuneWinAppUtil.exe' }
        Mock -ModuleName Silentwrap Invoke-SWIntuneWinAppUtil {
            Set-Content -LiteralPath (Join-Path $OutputFolder 'Invoke-AppDeployToolkit.intunewin') -Value 'intunewin'
            Set-Content -LiteralPath $LogPath -Value 'done'
            0
        }
    }

    It 'builds the .intunewin for a package that passed its test' {
        $package = New-TestedPackage

        $result = New-SWIntuneWin -PackageRoot $package.Path

        $result.IntuneWinPath | Should -Be (Join-Path $package.Path 'Output/Contoso_Editor_2.4.1.intunewin')
        Test-Path -LiteralPath $result.IntuneWinPath | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $package.Path 'Output/Invoke-AppDeployToolkit.intunewin') | Should -BeFalse
        $result.PSObject.TypeNames | Should -Contain 'Silentwrap.IntuneWin'
        Should -Invoke -ModuleName Silentwrap Invoke-SWIntuneWinAppUtil -Times 1 -Exactly -ParameterFilter {
            $SourceFolder -eq (Join-Path $package.Path 'Package') -and $SetupFile -eq (Join-Path $package.Path 'Package/Invoke-AppDeployToolkit.exe')
        }
        $metadata = Read-Metadata $package
        $metadata.IntuneWin.FileName | Should -Be 'Contoso_Editor_2.4.1.intunewin'
        $metadata.IntuneWin.Sha256 | Should -Be (Get-FileHash -LiteralPath $result.IntuneWinPath -Algorithm SHA256).Hash
        $metadata.IntuneWin.IntuneWinAppUtilVersion | Should -Be '1.8.7'
    }

    It 'refuses a package that was never tested' {
        $file = New-SWTestInstaller -Kind Nsis -Directory $installers
        $package = New-SWPackage -Path $file.FullName -OutputPath (Join-Path $fixtures ('out-' + [guid]::NewGuid().ToString('N'))) -AppVersion '1.0'

        { New-SWIntuneWin -PackageRoot $package.Path -ErrorAction Stop } | Should -Throw '*has not been tested*'
        Should -Invoke -ModuleName Silentwrap Invoke-SWIntuneWinAppUtil -Times 0 -Exactly
    }

    It 'refuses a package whose last test failed' {
        $package = New-TestedPackage -Passed $false

        { New-SWIntuneWin -PackageRoot $package.Path -ErrorAction Stop } | Should -Throw '*last test of this package failed*'
        Should -Invoke -ModuleName Silentwrap Invoke-SWIntuneWinAppUtil -Times 0 -Exactly
    }

    It 'refuses a package that changed after its test' {
        $package = New-TestedPackage
        Add-Content -LiteralPath $package.ScriptPath -Value '# edited after the test'

        { New-SWIntuneWin -PackageRoot $package.Path -ErrorAction Stop } | Should -Throw '*changed since it was tested*'
        Should -Invoke -ModuleName Silentwrap Invoke-SWIntuneWinAppUtil -Times 0 -Exactly
    }

    It 'stops when IntuneWinAppUtil fails' {
        Mock -ModuleName Silentwrap Invoke-SWIntuneWinAppUtil { Set-Content -LiteralPath $LogPath -Value 'error'; 1 }
        $package = New-TestedPackage

        { New-SWIntuneWin -PackageRoot $package.Path -ErrorAction Stop } | Should -Throw '*exit code 1*'
        (Read-Metadata $package).PSObject.Properties['IntuneWin'] | Should -BeNullOrEmpty
    }
}

Describe 'Export-SWReport' {
    BeforeEach {
        Mock -ModuleName Silentwrap Invoke-SWAdtTemplate { New-SWTestPsadtTemplate -Destination $Destination -Name $Name }
    }

    Context 'A package that passed (EXE)' {
        BeforeAll {
            Mock -ModuleName Silentwrap Invoke-SWAdtTemplate { New-SWTestPsadtTemplate -Destination $Destination -Name $Name }
            Mock -ModuleName Silentwrap Test-SWIsWindows { $true }
            Mock -ModuleName Silentwrap Get-SWIntuneWinAppUtil { 'C:\cache\IntuneWinAppUtil.exe' }
            Mock -ModuleName Silentwrap Invoke-SWIntuneWinAppUtil { Set-Content -LiteralPath (Join-Path $OutputFolder 'Invoke-AppDeployToolkit.intunewin') -Value 'x'; Set-Content -LiteralPath $LogPath -Value ''; 0 }
            $package = New-TestedPackage
            New-SWIntuneWin -PackageRoot $package.Path | Out-Null
            $result = Export-SWReport -PackageRoot $package.Path
            $report = Get-Content -LiteralPath $result.ReportPath -Raw
            $intune = Get-Content -LiteralPath $result.IntuneJsonPath -Raw | ConvertFrom-Json
        }

        It 'says the test passed and how it was run' {
            $result.Passed | Should -BeTrue
            $report | Should -Match '\*\*Result: Passed\.\*\* Tested in Windows Sandbox at \d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2} UTC\.'
            $report | Should -Match '\| Install \| `Invoke-AppDeployToolkit\.exe -DeploymentType Install -DeployMode Silent` \| 0 \| Success \| 12\.5 \|'
            $report | Should -Match 'Detection rule after install: \*\*found\*\*'
            $report | Should -Match 'Detection rule after uninstall: \*\*not found\*\*'
            $report | Should -Match 'running as administrator: True'
        }

        It 'describes the detection rule in words' {
            $report | Should -Match ([regex]::Escape('Registry key `HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Contoso Editor` exists and its value `DisplayVersion` is version 2.4.1 or later.'))
        }

        It 'lists the package, the logs and the tool that built it' {
            $report | Should -Match 'Contoso\\_Editor\\_2\.4\.1\.intunewin'
            $report | Should -Match ([regex]::Escape('- Log: `Tests/run-1/results/logs/PSAppDeployToolkit_Install.log`'))
            $report | Should -Match 'Built with IntuneWinAppUtil 1\.8\.7'
        }

        It 'shows the deployment code in a fenced block' {
            $report | Should -Match '(?m)^~~~powershell$'
            $report | Should -Match ([regex]::Escape("Start-ADTProcess -FilePath (Join-Path -Path `$adtSession.DirFiles -ChildPath 'nsis-setup.exe') -ArgumentList '/S'"))
        }

        It 'writes the Intune settings with Graph win32LobApp names' {
            $app = $intune.win32LobApp
            $app.'@odata.type' | Should -Be '#microsoft.graph.win32LobApp'
            $app.displayName | Should -Be 'Contoso Editor'
            $app.displayVersion | Should -Be '2.4.1'
            $app.publisher | Should -Be 'Contoso Ltd'
            $app.fileName | Should -Be 'Contoso_Editor_2.4.1.intunewin'
            $app.setupFilePath | Should -Be 'Invoke-AppDeployToolkit.exe'
            $app.installCommandLine | Should -Be 'Invoke-AppDeployToolkit.exe -DeploymentType Install -DeployMode Silent'
            $app.uninstallCommandLine | Should -Be 'Invoke-AppDeployToolkit.exe -DeploymentType Uninstall -DeployMode Silent'
            $app.applicableArchitectures | Should -Be 'x64'
            $app.installExperience.runAsAccount | Should -Be 'system'
            $app.installExperience.deviceRestartBehavior | Should -Be 'basedOnReturnCode'
            @($app.returnCodes).Count | Should -Be 5
            ($app.returnCodes | Where-Object returnCode -EQ 3010).type | Should -Be 'softReboot'
        }

        It 'writes the proven registry rule' {
            $rule = @($intune.win32LobApp.rules)[0]
            $rule.'@odata.type' | Should -Be '#microsoft.graph.win32LobAppRegistryRule'
            $rule.ruleType | Should -Be 'detection'
            $rule.keyPath | Should -Be 'HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Contoso Editor'
            $rule.valueName | Should -Be 'DisplayVersion'
            $rule.operationType | Should -Be 'version'
            $rule.operator | Should -Be 'greaterThanOrEqual'
            $rule.comparisonValue | Should -Be '2.4.1'
            $rule.check32BitOn64System | Should -BeFalse
        }

        It 'includes the .intunewin details' {
            $intune.IntuneWin.FileName | Should -Be 'Contoso_Editor_2.4.1.intunewin'
            $intune.IntuneWin.Sha256 | Should -Match '^[0-9A-F]{64}$'
        }
    }

    Context 'Other packages' {
        BeforeEach {
            Mock -ModuleName Silentwrap Invoke-SWAdtTemplate { New-SWTestPsadtTemplate -Destination $Destination -Name $Name }
        }

        It 'writes an MSI product code rule' {
            $package = New-TestedPackage -Kind Msi

            $result = Export-SWReport -PackageRoot $package.Path
            $rule = @((Get-Content -LiteralPath $result.IntuneJsonPath -Raw | ConvertFrom-Json).win32LobApp.rules)[0]

            $rule.'@odata.type' | Should -Be '#microsoft.graph.win32LobAppProductCodeRule'
            $rule.productCode | Should -Be '{11111111-2222-3333-4444-555555555555}'
            $rule.productVersionOperator | Should -Be 'notConfigured'
            Get-Content -LiteralPath $result.ReportPath -Raw | Should -Match 'MSI product code `\{11111111-2222-3333-4444-555555555555\}` is installed\.'
        }

        It 'reports a failed test, lists the failures and writes no intune.json' {
            $package = New-TestedPackage -Passed $false
            Set-Content -LiteralPath (Join-Path $package.Path 'intune.json') -Value '{}'

            $result = Export-SWReport -PackageRoot $package.Path -WarningAction SilentlyContinue

            $result.Passed | Should -BeFalse
            $result.IntuneJsonPath | Should -BeNullOrEmpty
            Test-Path -LiteralPath (Join-Path $package.Path 'intune.json') | Should -BeFalse
            $report = Get-Content -LiteralPath $result.ReportPath -Raw
            $report | Should -Match '\*\*Result: Failed\.\*\*'
            $report | Should -Match '## Failures'
            $report | Should -Match 'Install ended with exit code 1603 \(Failed\)\.'
            $report | Should -Not -Match '## Intune app settings'
        }

        It 'reports a package that was never tested' {
            $file = New-SWTestInstaller -Kind Nsis -Directory $installers
            $package = New-SWPackage -Path $file.FullName -OutputPath (Join-Path $fixtures ('out-' + [guid]::NewGuid().ToString('N'))) -AppVersion '1.0'

            $result = Export-SWReport -PackageRoot $package.Path -WarningAction SilentlyContinue

            Get-Content -LiteralPath $result.ReportPath -Raw | Should -Match '\*\*Result: not tested\.\*\*'
            $result.IntuneJsonPath | Should -BeNullOrEmpty
        }

        It 'uses the version and publisher the app registered, and says what the installer said' {
            Mock -ModuleName Silentwrap Test-SWIsWindows { $true }
            $package = New-TestedPackage -RegisteredVersion '2.4.1.0' -RegisteredPublisher 'Contoso Software'

            $result = Export-SWReport -PackageRoot $package.Path
            $app = (Get-Content -LiteralPath $result.IntuneJsonPath -Raw | ConvertFrom-Json).win32LobApp
            $report = Get-Content -LiteralPath $result.ReportPath -Raw

            $app.displayVersion | Should -Be '2.4.1.0'
            $app.publisher | Should -Be 'Contoso Software'
            $app.description | Should -Be 'Contoso Editor 2.4.1.0 by Contoso Software. Packaged with PSAppDeployToolkit and tested by Silentwrap (install, detect, uninstall, detect gone).'
            $report | Should -Match ([regex]::Escape('| Version | 2.4.1.0 (as registered in Add or Remove Programs; the installer says 2.4.1) |'))
            $report | Should -Match ([regex]::Escape('| Publisher | Contoso Software (as registered in Add or Remove Programs; the installer says Contoso Ltd) |'))
            $report | Should -Match '# Test report: Contoso Editor 2\.4\.1\.0'
        }

        It 'escapes Markdown and HTML in values from the installer' {
            Mock -ModuleName Silentwrap Test-SWIsWindows { $true }
            $package = New-TestedPackage -Name '<img src=x onerror=alert(1)> | *bold* [link](http://x)'

            $report = Get-Content -LiteralPath (Export-SWReport -PackageRoot $package.Path).ReportPath -Raw

            # Outside code blocks every < is escaped with a backslash, so Markdown shows it as text.
            $prose = [regex]::Replace($report, '(?ms)^(~{3,})powershell$.*?^\1$', '')
            $prose | Should -Not -Match '(?<!\\)<img'
            # Inside the fenced code block the exact PowerShell line is shown, which Markdown renders as text.
            $report | Should -Match ([regex]::Escape("Uninstall-ADTApplication -Name '<img src=x onerror=alert(1)> | *bold* [link](http://x)'"))
            $report | Should -Match ([regex]::Escape('\<img src=x onerror=alert(1)\> \| \*bold\* \[link\](http://x)'))
        }
    }
}
