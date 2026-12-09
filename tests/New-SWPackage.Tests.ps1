BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../Silentwrap/Silentwrap.psd1') -Force
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')

    $fixtures = Join-Path ([System.IO.Path]::GetTempPath()) ('silentwrap-tests-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $fixtures | Out-Null
    $installers = Join-Path $fixtures 'installers'
    New-Item -ItemType Directory -Path $installers | Out-Null

    # Commands that the stand-in template and Silentwrap's generated code may call.
    $allowedCommands = @('Show-ADTInstallationPrompt', 'Start-ADTMsiProcess', 'Start-ADTProcess', 'Uninstall-ADTApplication', 'Join-Path')

    function Get-TestInfo {
        param([string]$Kind, [hashtable]$Set = @{})
        $file = New-SWTestInstaller -Kind $Kind -Directory $installers
        $info = Get-SWInstallerInfo -Path $file.FullName
        foreach ($key in $Set.Keys) {
            $info.$key = $Set[$key]
        }
        return $info
    }

    function Get-Script {
        param($Package)
        return [System.IO.File]::ReadAllText($Package.ScriptPath)
    }
}

AfterAll {
    Remove-Item -LiteralPath $fixtures -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Module -Name Silentwrap -ErrorAction SilentlyContinue
}

Describe 'New-SWPackage' {
    BeforeEach {
        Mock -ModuleName Silentwrap Invoke-SWAdtTemplate { New-SWTestPsadtTemplate -Destination $Destination -Name $Name }
        $output = Join-Path $fixtures ('out-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $output | Out-Null
    }

    Context 'An EXE installer' {
        BeforeAll {
            Mock -ModuleName Silentwrap Invoke-SWAdtTemplate { New-SWTestPsadtTemplate -Destination $Destination -Name $Name }
            $exeOutput = Join-Path $fixtures 'exe-package'
            $info = Get-TestInfo -Kind Nsis -Set @{ ProductName = 'Contoso Editor'; Publisher = 'Contoso Ltd'; ProductVersion = '8.9.1' }
            $package = $info | New-SWPackage -OutputPath $exeOutput
            $scriptText = Get-Script $package
        }

        It 'creates the package folder layout' {
            $package.Path | Should -Be (Join-Path (Resolve-Path $exeOutput).Path 'Contoso_Editor_8.9.1')
            $package.PackagePath | Should -Be (Join-Path $package.Path 'Package')
            Test-Path -LiteralPath $package.ScriptPath | Should -BeTrue
            Test-Path -LiteralPath (Join-Path $package.Path 'silentwrap.json') | Should -BeTrue
            $package.PSObject.TypeNames | Should -Contain 'Silentwrap.Package'
        }

        It 'copies the installer into Files and removes the placeholder file' {
            $files = @(Get-ChildItem -LiteralPath (Join-Path $package.PackagePath 'Files'))
            $files.Name | Should -Be @('nsis-setup.exe')
            (Get-FileHash -LiteralPath $package.InstallerFile).Hash | Should -Be $info.Sha256
        }

        It 'fills in the $adtSession values' {
            $values = Get-SWTestSessionValue -ScriptText $scriptText
            $values.AppVendor | Should -BeExactly 'Contoso Ltd'
            $values.AppName | Should -BeExactly 'Contoso Editor'
            $values.AppVersion | Should -BeExactly '8.9.1'
            $values.AppScriptAuthor | Should -BeExactly 'Silentwrap'
            $values.AppScriptDate | Should -Match '^\d{4}-\d{2}-\d{2}$'
        }

        It 'installs with the documented switches' {
            $calls = Get-SWTestCommandCall -ScriptText $scriptText -FunctionName 'Install-ADTDeployment'
            $install = $calls | Where-Object { $_.Name -eq 'Start-ADTProcess' }
            $install.Text | Should -BeExactly "Start-ADTProcess -FilePath (Join-Path -Path `$adtSession.DirFiles -ChildPath 'nsis-setup.exe') -ArgumentList '/S'"
        }

        It 'uninstalls by the exact app name with the uninstall switches' {
            $calls = Get-SWTestCommandCall -ScriptText $scriptText -FunctionName 'Uninstall-ADTDeployment'
            $calls.Text | Should -Contain "Uninstall-ADTApplication -Name 'Contoso Editor' -NameMatch Exact -ApplicationType EXE -ArgumentList '/S' -WaitForChildProcesses"
        }

        It 'repairs by running the installer again' {
            $calls = Get-SWTestCommandCall -ScriptText $scriptText -FunctionName 'Repair-ADTDeployment'
            $calls.Name | Should -Contain 'Start-ADTProcess'
        }

        It 'removes the sample end-of-install prompt' {
            (Get-SWTestCommandCall -ScriptText $scriptText).Name | Should -Not -Contain 'Show-ADTInstallationPrompt'
        }

        It 'removes the signature block, which is no longer valid' {
            $scriptText | Should -Not -Match 'SIG # Begin signature block'
            $package.Warnings | Should -Contain 'The generated script is not signed. Sign it if your organisation requires signed scripts.'
        }

        It 'adds a header that names the installer and its hash' {
            $scriptText | Should -Match ([regex]::Escape("## Installer: nsis-setup.exe (Nsis), SHA256 $($info.Sha256)."))
        }

        It 'keeps the template encoding (UTF-8 with BOM) and line endings (CRLF)' {
            $bytes = [System.IO.File]::ReadAllBytes($package.ScriptPath)
            $bytes[0..2] | Should -Be @(0xEF, 0xBB, 0xBF)
            ($scriptText -split "`r`n").Count | Should -Be ($scriptText -split "`n").Count
        }

        It 'writes a script that parses without errors' {
            $errors = $null
            [void][System.Management.Automation.Language.Parser]::ParseInput($scriptText, [ref]$null, [ref]$errors)
            $errors | Should -BeNullOrEmpty
        }

        It 'warns that the uninstall name is not confirmed yet' {
            ($package.Warnings -join "`n") | Should -Match "named exactly 'Contoso Editor'"
        }

        It 'records what it detected and generated in silentwrap.json' {
            $metadata = Get-Content -LiteralPath (Join-Path $package.Path 'silentwrap.json') -Raw | ConvertFrom-Json
            $metadata.SchemaVersion | Should -Be 1
            $metadata.PSAppDeployToolkitVersion | Should -Be '4.1.8'
            $metadata.Installer.Sha256 | Should -Be $info.Sha256
            $metadata.Installer.InstallerType | Should -Be 'Nsis'
            $metadata.App.UninstallDisplayName | Should -Be 'Contoso Editor'
            $metadata.Commands.Install | Should -Be 'Invoke-AppDeployToolkit.exe -DeploymentType Install -DeployMode Silent'
            $metadata.Deployment.Install | Should -Contain "Start-ADTProcess -FilePath (Join-Path -Path `$adtSession.DirFiles -ChildPath 'nsis-setup.exe') -ArgumentList '/S'"
        }

        It 'gives the Intune install and uninstall commands' {
            $package.InstallCommand | Should -Be 'Invoke-AppDeployToolkit.exe -DeploymentType Install -DeployMode Silent'
            $package.UninstallCommand | Should -Be 'Invoke-AppDeployToolkit.exe -DeploymentType Uninstall -DeployMode Silent'
        }
    }

    Context 'An MSI installer' {
        It 'installs from the file and uninstalls by ProductCode' {
            $info = Get-TestInfo -Kind Msi -Set @{ ProductName = 'Contoso App'; ProductVersion = '1.2.3'; ProductCode = '{11111111-2222-3333-4444-555555555555}'; Architecture = 'x64'; Warnings = @() }

            $package = New-SWPackage -InstallerInfo $info -OutputPath $output
            $scriptText = Get-Script $package

            (Get-SWTestCommandCall -ScriptText $scriptText -FunctionName 'Install-ADTDeployment').Text | Should -Contain "Start-ADTMsiProcess -Action Install -FilePath 'product.msi'"
            (Get-SWTestCommandCall -ScriptText $scriptText -FunctionName 'Uninstall-ADTDeployment').Text | Should -Contain "Start-ADTMsiProcess -Action Uninstall -ProductCode '{11111111-2222-3333-4444-555555555555}'"
            (Get-SWTestCommandCall -ScriptText $scriptText -FunctionName 'Repair-ADTDeployment').Text | Should -Contain "Start-ADTMsiProcess -Action Repair -FilePath 'product.msi'"
            (Get-SWTestSessionValue -ScriptText $scriptText).AppArch | Should -Be 'x64'
            ($package.Warnings -join "`n") | Should -Not -Match 'named exactly'
        }

        It 'adds ALLUSERS=1 when the MSI may install per user' {
            $info = Get-TestInfo -Kind Msi -Set @{ ProductVersion = '1.0'; ProductCode = '{11111111-2222-3333-4444-555555555555}'; Warnings = @("ALLUSERS is '2' and MSIINSTALLPERUSER is '1', so this MSI may install per user. For a device install, pass ALLUSERS=1.") }

            $package = New-SWPackage -InstallerInfo $info -OutputPath $output

            (Get-SWTestCommandCall -ScriptText (Get-Script $package) -FunctionName 'Install-ADTDeployment').Text | Should -Contain "Start-ADTMsiProcess -Action Install -FilePath 'product.msi' -AdditionalArgumentList 'ALLUSERS=1'"
        }

        It 'uninstalls by file and warns when the ProductCode is not known' {
            $info = Get-TestInfo -Kind Msi -Set @{ ProductVersion = '1.0'; ProductCode = $null }

            $package = New-SWPackage -InstallerInfo $info -OutputPath $output

            (Get-SWTestCommandCall -ScriptText (Get-Script $package) -FunctionName 'Uninstall-ADTDeployment').Text | Should -Contain "Start-ADTMsiProcess -Action Uninstall -FilePath 'product.msi'"
            ($package.Warnings -join "`n") | Should -Match 'ProductCode is not known'
        }
    }

    Context 'Other installer types' {
        It 'waits for child processes only for uninstallers that need it' {
            $nsis = New-SWPackage -InstallerInfo (Get-TestInfo -Kind Nsis -Set @{ ProductName = 'Nsis App'; ProductVersion = '1.0' }) -OutputPath $output
            $inno = New-SWPackage -InstallerInfo (Get-TestInfo -Kind InnoSetup -Set @{ ProductName = 'Inno App'; ProductVersion = '1.0' }) -OutputPath $output

            (Get-SWTestCommandCall -ScriptText (Get-Script $nsis) -FunctionName 'Uninstall-ADTDeployment').Text | Should -Match '-WaitForChildProcesses$'
            (Get-SWTestCommandCall -ScriptText (Get-Script $inno) -FunctionName 'Uninstall-ADTDeployment').Text | Should -Not -Match 'WaitForChildProcesses'
        }

        It 'leaves out uninstall arguments when the rules have none (InstallShield)' {
            $info = Get-TestInfo -Kind InstallShield -Set @{ ProductName = 'Contoso Suite'; ProductVersion = '5.0' }

            $package = New-SWPackage -InstallerInfo $info -OutputPath $output
            $calls = Get-SWTestCommandCall -ScriptText (Get-Script $package) -FunctionName 'Uninstall-ADTDeployment'

            $calls.Text | Should -Contain "Uninstall-ADTApplication -Name 'Contoso Suite' -NameMatch Exact -ApplicationType EXE"
            (Get-SWTestCommandCall -ScriptText (Get-Script $package) -FunctionName 'Install-ADTDeployment').Text |
                Should -Contain "Start-ADTProcess -FilePath (Join-Path -Path `$adtSession.DirFiles -ChildPath 'installshield-setup.exe') -ArgumentList '/s /v`"/qn REBOOT=ReallySuppress`"'"
        }

        It 'refuses an Unknown installer and creates nothing' {
            $file = New-SWTestInstaller -Kind PlainExe -Directory $installers

            { New-SWPackage -Path $file.FullName -OutputPath $output -AppVersion '1.0' -ErrorAction Stop } | Should -Throw '*could not recognise*-InstallArguments*'
            @(Get-ChildItem -LiteralPath $output).Count | Should -Be 0
            Should -Invoke -ModuleName Silentwrap Invoke-SWAdtTemplate -Times 0 -Exactly
        }

        It 'packages an Unknown installer with switches the user gives' {
            $file = New-SWTestInstaller -Kind PlainExe -Directory $installers

            $package = New-SWPackage -Path $file.FullName -OutputPath $output -AppName 'Vendor Tool' -AppVersion '1.0' -InstallArguments '-silent -accepteula' -UninstallArguments '-silent'

            $install = Get-SWTestCommandCall -ScriptText (Get-Script $package) -FunctionName 'Install-ADTDeployment'
            $install.Text | Should -Contain "Start-ADTProcess -FilePath (Join-Path -Path `$adtSession.DirFiles -ChildPath 'plain.exe') -ArgumentList '-silent -accepteula'"
            (Get-SWTestCommandCall -ScriptText (Get-Script $package) -FunctionName 'Uninstall-ADTDeployment').Text |
                Should -Contain "Uninstall-ADTApplication -Name 'Vendor Tool' -NameMatch Exact -ApplicationType EXE -ArgumentList '-silent'"
            (Get-Script $package) | Should -Match 'silent switches given to New-SWPackage'
            $metadata = Get-Content -LiteralPath (Join-Path $package.Path 'silentwrap.json') -Raw | ConvertFrom-Json
            $metadata.Installer.SwitchesSource | Should -Be 'User'
            $metadata.Installer.InstallArguments | Should -Be '-silent -accepteula'
            ($metadata.Warnings -join "`n") | Should -Match 'not detected'
        }

        It 'uses given switches over the detected ones' {
            $info = Get-TestInfo -Kind InstallShield -Set @{ ProductName = 'Contoso Suite'; ProductVersion = '5.0' }

            $package = New-SWPackage -InstallerInfo $info -OutputPath $output -InstallArguments '/s /f1"C:\setup.iss"'

            (Get-SWTestCommandCall -ScriptText (Get-Script $package) -FunctionName 'Install-ADTDeployment').Text |
                Should -Contain "Start-ADTProcess -FilePath (Join-Path -Path `$adtSession.DirFiles -ChildPath 'installshield-setup.exe') -ArgumentList '/s /f1`"C:\setup.iss`"'"
            (Get-Content -LiteralPath (Join-Path $package.Path 'silentwrap.json') -Raw | ConvertFrom-Json).Installer.SwitchesSource | Should -Be 'User'
        }

        It 'refuses custom switches for an MSI' {
            $file = New-SWTestInstaller -Kind Msi -Directory $installers

            { New-SWPackage -Path $file.FullName -OutputPath $output -AppName 'App' -AppVersion '1.0' -InstallArguments '/qn' -ErrorAction Stop } | Should -Throw '*for .exe installers*'
        }

        It 'names the app after the file when the installer has no product name' {
            $file = New-SWTestInstaller -Kind PlainExe -Directory $installers

            $package = New-SWPackage -Path $file.FullName -OutputPath $output -AppVersion '1.0' -InstallArguments '/quiet'

            $package.AppName | Should -Be 'plain'
        }

        It 'asks for -AppVersion when the installer has no version' {
            $file = New-SWTestInstaller -Kind Nsis -Directory $installers

            { New-SWPackage -Path $file.FullName -OutputPath $output -ErrorAction Stop } | Should -Throw '*-AppVersion*'
            $package = New-SWPackage -Path $file.FullName -OutputPath $output -AppVersion '2.0'
            $package.AppVersion | Should -Be '2.0'
        }
    }

    Context 'Parameters' {
        It 'uses the given app details over the detected ones' {
            $info = Get-TestInfo -Kind WixBurn -Set @{ ProductName = 'Detected'; Publisher = 'Detected Inc'; ProductVersion = '1.0' }

            $package = New-SWPackage -InstallerInfo $info -OutputPath $output -AppName 'Given' -AppVendor 'Given Ltd' -AppVersion '2.0' -AppArchitecture arm64 -UninstallDisplayName 'Given (Machine)'
            $scriptText = Get-Script $package
            $values = Get-SWTestSessionValue -ScriptText $scriptText

            $values.AppName | Should -Be 'Given'
            $values.AppVendor | Should -Be 'Given Ltd'
            $values.AppVersion | Should -Be '2.0'
            $values.AppArch | Should -Be 'arm64'
            (Get-SWTestCommandCall -ScriptText $scriptText -FunctionName 'Uninstall-ADTDeployment').Text |
                Should -Contain "Uninstall-ADTApplication -Name 'Given (Machine)' -NameMatch Exact -ApplicationType EXE -ArgumentList '/uninstall /quiet /norestart'"
        }

        It 'makes a safe folder name' {
            $info = Get-TestInfo -Kind Nsis -Set @{ ProductName = 'Notepad++ <x64>: "beta"'; ProductVersion = '8.9' }

            (New-SWPackage -InstallerInfo $info -OutputPath $output).Path | Should -Match '[\\/]Notepad_x64_beta_8\.9$'
        }

        It 'creates nothing with -WhatIf' {
            $info = Get-TestInfo -Kind Nsis -Set @{ ProductVersion = '1.0' }

            New-SWPackage -InstallerInfo $info -OutputPath $output -WhatIf

            @(Get-ChildItem -LiteralPath $output).Count | Should -Be 0
            Should -Invoke -ModuleName Silentwrap Invoke-SWAdtTemplate -Times 0 -Exactly
        }
    }

    Context 'An existing package folder' {
        It 'is replaced only with -Force' {
            $info = Get-TestInfo -Kind Nsis -Set @{ ProductName = 'Again'; ProductVersion = '1.0' }
            $first = New-SWPackage -InstallerInfo $info -OutputPath $output
            Set-Content -LiteralPath (Join-Path $first.Path 'old.txt') -Value 'old'

            { New-SWPackage -InstallerInfo $info -OutputPath $output -ErrorAction Stop } | Should -Throw '*-Force*'
            New-SWPackage -InstallerInfo $info -OutputPath $output -Force | Out-Null

            Test-Path -LiteralPath (Join-Path $first.Path 'old.txt') | Should -BeFalse
            Test-Path -LiteralPath (Join-Path $first.Path 'silentwrap.json') | Should -BeTrue
        }

        It 'is never removed when Silentwrap did not create it, even with -Force' {
            $info = Get-TestInfo -Kind Nsis -Set @{ ProductName = 'Precious'; ProductVersion = '1.0' }
            $folder = Join-Path $output 'Precious_1.0'
            New-Item -ItemType Directory -Path $folder | Out-Null
            Set-Content -LiteralPath (Join-Path $folder 'keep.txt') -Value 'keep'

            { New-SWPackage -InstallerInfo $info -OutputPath $output -Force -ErrorAction Stop } | Should -Throw '*not created by Silentwrap*'
            Get-Content -LiteralPath (Join-Path $folder 'keep.txt') | Should -Be 'keep'
        }
    }

    Context 'Values from the installer are untrusted' {
        It 'quotes a hostile <Name> so it stays text' -ForEach @(
            @{ Name = 'product name'; Value = "x'; Start-Process calc; '" }
            @{ Name = 'name with typographic quotes'; Value = ('x' + [char]0x2019 + '; Start-Process calc; ' + [char]0x2018) }
            @{ Name = 'name with a new line'; Value = "x`r`nStart-Process calc`r`n#" }
            @{ Name = 'subexpression'; Value = 'x $(Start-Process calc) @(Start-Process calc)' }
        ) {
            $info = Get-TestInfo -Kind Nsis -Set @{ ProductName = $Value; Publisher = $Value; ProductVersion = '1.0' }

            $package = New-SWPackage -InstallerInfo $info -OutputPath $output
            $scriptText = Get-Script $package

            $errors = $null
            [void][System.Management.Automation.Language.Parser]::ParseInput($scriptText, [ref]$null, [ref]$errors)
            $errors | Should -BeNullOrEmpty
            (Get-SWTestCommandCall -ScriptText $scriptText).Name | Where-Object { $_ -notin $allowedCommands } | Should -BeNullOrEmpty
            $expected = [regex]::Replace($Value, '[\p{Cc}]', '')
            (Get-SWTestSessionValue -ScriptText $scriptText).AppName | Should -BeExactly $expected
            (Get-SWTestSessionValue -ScriptText $scriptText).AppVendor | Should -BeExactly $expected
        }

        It 'quotes an installer file name with an apostrophe' {
            $folder = Join-Path $installers 'quoted'
            New-Item -ItemType Directory -Path $folder -Force | Out-Null
            $source = New-SWTestInstaller -Kind Nsis -Directory $folder
            $quotedPath = Join-Path $folder "o'brien setup.exe"
            Move-Item -LiteralPath $source.FullName -Destination $quotedPath -Force
            $info = Get-SWInstallerInfo -Path $quotedPath

            $package = New-SWPackage -InstallerInfo $info -OutputPath $output -AppVersion '1.0'
            $calls = Get-SWTestCommandCall -ScriptText (Get-Script $package) -FunctionName 'Install-ADTDeployment'

            $calls.Text | Should -Contain "Start-ADTProcess -FilePath (Join-Path -Path `$adtSession.DirFiles -ChildPath 'o''brien setup.exe') -ArgumentList '/S'"
            Test-Path -LiteralPath $package.InstallerFile | Should -BeTrue
        }
    }
}
