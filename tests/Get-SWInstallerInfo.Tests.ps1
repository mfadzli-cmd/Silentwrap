BeforeDiscovery {
    $onWindows = [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT
}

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

Describe 'Get-SWInstallerInfo' {
    Context 'Executable installers' {
        It 'detects <Kind> as <Type> with <Confidence> confidence' -ForEach @(
            @{ Kind = 'Nsis'; Type = 'Nsis'; Confidence = 'High'; Install = '/S'; Marker = 'NSIS header signature' }
            @{ Kind = 'InnoSetup'; Type = 'InnoSetup'; Confidence = 'High'; Install = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP-'; Marker = 'Inno Setup data header' }
            @{ Kind = 'InnoSetupLoader'; Type = 'InnoSetup'; Confidence = 'High'; Install = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP-'; Marker = 'Inno Setup loader table' }
            @{ Kind = 'WixBurn'; Type = 'WixBurn'; Confidence = 'High'; Install = '/quiet /norestart'; Marker = '.wixburn PE section' }
            @{ Kind = 'SevenZip'; Type = 'SevenZip'; Confidence = 'High'; Install = '/S'; Marker = '7-Zip installer file name' }
            @{ Kind = 'InstallShield'; Type = 'InstallShield'; Confidence = 'Medium'; Install = '/s /v"/qn REBOOT=ReallySuppress"'; Marker = 'InstallShield in version info' }
        ) {
            $file = New-SWTestInstaller -Kind $Kind -Directory $fixtures

            $result = Get-SWInstallerInfo -Path $file.FullName

            $result.InstallerType | Should -Be $Type
            $result.Confidence | Should -Be $Confidence
            $result.InstallArguments | Should -BeExactly $Install
            $result.Evidence.Marker | Should -Contain $Marker
            $result.Documentation | Should -Match '^https://'
            $result.Warnings | Should -BeNullOrEmpty
        }

        It 'shows the Inno Setup version it found as evidence' {
            $file = New-SWTestInstaller -Kind InnoSetup -Directory $fixtures

            $result = Get-SWInstallerInfo -Path $file.FullName

            $evidence = $result.Evidence | Where-Object { $_.Marker -eq 'Inno Setup data header' }
            $evidence.Detail | Should -BeExactly 'Inno Setup Setup Data (6.2.2)'
            $evidence.Offset | Should -BeGreaterThan 0
        }

        It 'reports the architecture of the installer program' {
            $file = New-SWTestInstaller -Kind WixBurn -Directory $fixtures

            $result = Get-SWInstallerInfo -Path $file.FullName

            $result.InstallerArchitecture | Should -Be 'x64'
            $result.Architecture | Should -BeNullOrEmpty
        }

        It 'gives the uninstall arguments for the detected type' {
            $file = New-SWTestInstaller -Kind WixBurn -Directory $fixtures

            (Get-SWInstallerInfo -Path $file.FullName).UninstallArguments | Should -BeExactly '/uninstall /quiet /norestart'
        }

        It 'does not guess switches for an executable without known markers' {
            $file = New-SWTestInstaller -Kind PlainExe -Directory $fixtures

            $result = Get-SWInstallerInfo -Path $file.FullName

            $result.InstallerType | Should -Be 'Unknown'
            $result.Confidence | Should -Be 'None'
            $result.InstallArguments | Should -BeNullOrEmpty
            $result.UninstallArguments | Should -BeNullOrEmpty
            $result.Warnings | Should -Match 'No known installer markers'
        }

        It 'uses the version numbers when the version text differs, as Notepad++ does' {
            Mock -ModuleName Silentwrap Get-SWVersionInfo {
                [pscustomobject]@{
                    ProductName          = 'Notepad++'
                    ProductVersion       = '8.991'
                    FileDescription      = 'Notepad++ : a free (GNU) source code editor'
                    FileVersion          = '8.9.9.1'
                    CompanyName          = 'Don HO'
                    Comments             = $null
                    ProductVersionNumber = '8.9.9.1'
                }
            }
            $file = New-SWTestInstaller -Kind Nsis -Directory $fixtures

            $result = Get-SWInstallerInfo -Path $file.FullName

            $result.ProductVersion | Should -BeExactly '8.9.9.1'
            ($result.Notes -join "`n") | Should -Match "version text is '8\.991'"
        }

        It 'falls back to the file name for the product name' {
            $file = New-SWTestInstaller -Kind PlainExe -Directory $fixtures

            (Get-SWInstallerInfo -Path $file.FullName).ProductName | Should -Be 'plain'
        }

        It 'takes the version and name from the file name when the installer has no version (VLC)' {
            $file = New-SWTestInstaller -Kind Nsis -Directory $fixtures
            $vlc = Join-Path $fixtures 'vlc-3.0.24-win64.exe'
            Copy-Item -LiteralPath $file.FullName -Destination $vlc -Force

            $result = Get-SWInstallerInfo -Path $vlc

            $result.InstallerType | Should -Be 'Nsis'
            $result.ProductVersion | Should -BeExactly '3.0.24'
            $result.ProductName | Should -BeExactly 'vlc'
            ($result.Notes -join "`n") | Should -Match 'took 3\.0\.24 from the file name'
        }

        It 'leaves the version empty when neither the installer nor its file name has one' {
            $file = New-SWTestInstaller -Kind Nsis -Directory $fixtures

            $result = Get-SWInstallerInfo -Path $file.FullName

            $result.ProductVersion | Should -BeNullOrEmpty
            $result.ProductName | Should -BeExactly 'nsis-setup'
        }
    }

    Context 'When markers of several types are found' {
        It 'picks the type with the highest confidence' {
            $path = Join-Path $fixtures 'mixed-high-medium.exe'
            New-SWTestPeFile -Path $path -Section @(
                @{ Name = '.rsrc'; Data = (Join-SWTestByte 'utf16:InstallShield' (New-Object byte[] 64)) }
            ) -Overlay (Join-SWTestByte 'hex:00000000EFBEADDE' 'NullsoftInst') | Out-Null

            $result = Get-SWInstallerInfo -Path $path

            $result.InstallerType | Should -Be 'Nsis'
            $result.Evidence.InstallerType | Should -Contain 'InstallShield'
            ($result.Notes -join "`n") | Should -Match 'Markers of other types were also found: InstallShield'
        }

        It 'picks the type listed first in the rules on a tie' {
            $path = Join-Path $fixtures 'mixed-tie.exe'
            New-SWTestPeFile -Path $path -Section @(
                @{ Name = '.wixburn'; Data = (New-Object byte[] 64) }
            ) -Overlay (Join-SWTestByte 'hex:00000000EFBEADDE' 'NullsoftInst') | Out-Null

            (Get-SWInstallerInfo -Path $path).InstallerType | Should -Be 'WixBurn'
        }
    }

    Context 'Large files' {
        It 'searches the start of the overlay even when it lies beyond ScanLimit' {
            $path = Join-Path $fixtures 'large-overlay.exe'
            New-SWTestPeFile -Path $path -Section @(
                @{ Name = '.text'; Data = (New-Object byte[] (2 * 1048576)) }
            ) -Overlay (Join-SWTestByte 'hex:00000000EFBEADDE' 'NullsoftInst') | Out-Null

            $result = Get-SWInstallerInfo -Path $path -ScanLimit 1048576

            $result.InstallerType | Should -Be 'Nsis'
            ($result.Evidence | Where-Object { $_.Marker -eq 'NSIS header signature' }).Offset | Should -BeGreaterThan 1048576
        }

        It 'does not search past ScanLimit outside the overlay' {
            $path = Join-Path $fixtures 'marker-past-limit.exe'
            $data = Join-SWTestByte (New-Object byte[] (1048576 + 4096)) 'Inno Setup Setup Data (6.0.0)'
            New-SWTestPeFile -Path $path -Section @(@{ Name = '.rsrc'; Data = $data }) | Out-Null

            (Get-SWInstallerInfo -Path $path -ScanLimit 1048576).InstallerType | Should -Be 'Unknown'
            (Get-SWInstallerInfo -Path $path -ScanLimit 4194304).InstallerType | Should -Be 'InnoSetup'
        }
    }

    Context 'MSI files' {
        It 'detects an MSI by its header and explains that details need Windows' {
            Mock -ModuleName Silentwrap Test-SWIsWindows { $false }
            $file = New-SWTestInstaller -Kind Msi -Directory $fixtures

            $result = Get-SWInstallerInfo -Path $file.FullName

            $result.InstallerType | Should -Be 'Msi'
            $result.Confidence | Should -Be 'Medium'
            $result.InstallArguments | Should -BeExactly '/qn /norestart'
            $result.ProductCode | Should -BeNullOrEmpty
            $result.Warnings | Should -Match 'only be read on Windows'
        }

        It 'uses the MSI properties when they can be read' {
            Mock -ModuleName Silentwrap Test-SWIsWindows { $true }
            Mock -ModuleName Silentwrap Get-SWMsiInfo {
                [pscustomobject]@{
                    Template          = 'x64;1033'
                    Architecture      = 'x64'
                    ProductCode       = '{11111111-2222-3333-4444-555555555555}'
                    ProductVersion    = '1.2.3'
                    ProductName       = 'Contoso App'
                    Manufacturer      = 'Contoso'
                    UpgradeCode       = '{66666666-7777-8888-9999-000000000000}'
                    ALLUSERS          = '1'
                    MSIINSTALLPERUSER = $null
                }
            }
            $file = New-SWTestInstaller -Kind Msi -Directory $fixtures

            $result = Get-SWInstallerInfo -Path $file.FullName

            $result.Confidence | Should -Be 'High'
            $result.ProductCode | Should -Be '{11111111-2222-3333-4444-555555555555}'
            $result.ProductName | Should -Be 'Contoso App'
            $result.ProductVersion | Should -Be '1.2.3'
            $result.Publisher | Should -Be 'Contoso'
            $result.Architecture | Should -Be 'x64'
            $result.Warnings | Should -BeNullOrEmpty
        }

        It 'warns when the MSI may install per user' {
            Mock -ModuleName Silentwrap Test-SWIsWindows { $true }
            Mock -ModuleName Silentwrap Get-SWMsiInfo {
                [pscustomobject]@{
                    Template = 'x64;1033'; Architecture = 'x64'; ProductCode = '{11111111-2222-3333-4444-555555555555}'
                    ProductVersion = '1.0'; ProductName = 'Per User'; Manufacturer = 'Contoso'; UpgradeCode = $null
                    ALLUSERS = '2'; MSIINSTALLPERUSER = '1'
                }
            }
            $file = New-SWTestInstaller -Kind Msi -Directory $fixtures

            (Get-SWInstallerInfo -Path $file.FullName).Warnings | Should -Match 'may install per user'
        }

        It 'keeps going with a warning when the MSI tables cannot be read' {
            Mock -ModuleName Silentwrap Test-SWIsWindows { $true }
            Mock -ModuleName Silentwrap Get-SWMsiInfo { throw 'The file is corrupt.' }
            $file = New-SWTestInstaller -Kind Msi -Directory $fixtures

            $result = Get-SWInstallerInfo -Path $file.FullName

            $result.InstallerType | Should -Be 'Msi'
            $result.Confidence | Should -Be 'Medium'
            $result.Warnings | Should -Match 'Could not read the MSI tables: The file is corrupt.'
        }

        It 'reads a real MSI database with the Windows Installer API' -Tag 'Windows' -Skip:(-not $onWindows) {
            $path = Join-Path $fixtures 'real-database.msi'
            New-SWTestMsiDatabase -Path $path -Property @{
                ProductCode    = '{A1B2C3D4-0000-1111-2222-333344445555}'
                UpgradeCode    = '{B1B2C3D4-0000-1111-2222-333344445555}'
                ProductName    = 'Silentwrap Test Product'
                ProductVersion = '2.4.6'
                Manufacturer   = 'Silentwrap Tests'
                ALLUSERS       = '1'
            } | Out-Null

            $result = Get-SWInstallerInfo -Path $path

            $result.InstallerType | Should -Be 'Msi'
            $result.Confidence | Should -Be 'High'
            $result.ProductCode | Should -Be '{A1B2C3D4-0000-1111-2222-333344445555}'
            $result.UpgradeCode | Should -Be '{B1B2C3D4-0000-1111-2222-333344445555}'
            $result.ProductName | Should -Be 'Silentwrap Test Product'
            $result.ProductVersion | Should -Be '2.4.6'
            $result.Publisher | Should -Be 'Silentwrap Tests'
            $result.Architecture | Should -Be 'x64'
            $result.Warnings | Should -BeNullOrEmpty
        }

        It 'releases the MSI file after reading it' -Tag 'Windows' -Skip:(-not $onWindows) {
            $path = Join-Path $fixtures 'released.msi'
            New-SWTestMsiDatabase -Path $path -Property @{ ProductCode = '{C1B2C3D4-0000-1111-2222-333344445555}'; ALLUSERS = '1' } | Out-Null

            Get-SWInstallerInfo -Path $path | Out-Null

            { Remove-Item -LiteralPath $path -ErrorAction Stop } | Should -Not -Throw
        }

        It 'does not treat other compound files as MSI' {
            $file = New-SWTestInstaller -Kind CompoundNotMsi -Directory $fixtures

            $result = Get-SWInstallerInfo -Path $file.FullName

            $result.InstallerType | Should -Be 'Unknown'
            $result.Warnings | Should -Match "extension is '.doc'"
        }
    }

    Context 'Other files and input' {
        It 'reports a file that is neither an MSI nor an executable' {
            $file = New-SWTestInstaller -Kind Text -Directory $fixtures

            $result = Get-SWInstallerInfo -Path $file.FullName

            $result.InstallerType | Should -Be 'Unknown'
            $result.Warnings | Should -Match 'not an MSI or a Windows executable'
        }

        It 'returns the file size and SHA256 hash' {
            $file = New-SWTestInstaller -Kind Nsis -Directory $fixtures

            $result = Get-SWInstallerInfo -Path $file.FullName

            $result.FileSize | Should -Be $file.Length
            $result.Sha256 | Should -Be (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
            $result.PSObject.TypeNames | Should -Contain 'Silentwrap.InstallerInfo'
        }

        It 'accepts files from the pipeline' {
            $folder = Join-Path $fixtures 'pipeline'
            New-Item -ItemType Directory -Path $folder -Force | Out-Null
            New-SWTestInstaller -Kind Nsis -Directory $folder | Out-Null
            New-SWTestInstaller -Kind WixBurn -Directory $folder | Out-Null

            $results = @(Get-ChildItem -LiteralPath $folder -File | Get-SWInstallerInfo)

            $results.Count | Should -Be 2
            ($results.InstallerType | Sort-Object) | Should -Be @('Nsis', 'WixBurn')
        }

        It 'writes an error for a folder and continues' {
            $file = New-SWTestInstaller -Kind Nsis -Directory $fixtures

            $results = @(Get-SWInstallerInfo -Path $fixtures, $file.FullName -ErrorAction SilentlyContinue -ErrorVariable problems)

            $results.Count | Should -Be 1
            $details = ($problems | ForEach-Object { '[{0}] {1}' -f $_.GetType().Name, $_ }) -join ' | '
            $problems.Count | Should -Be 1 -Because "only the folder error is expected. Errors: $details"
            "$($problems[0])" | Should -Match 'is a folder'
        }

        It 'records no errors for a valid MSI' -Tag 'Windows' -Skip:(-not $onWindows) {
            $path = Join-Path $fixtures 'no-errors.msi'
            New-SWTestMsiDatabase -Path $path -Property @{ ProductCode = '{D1B2C3D4-0000-1111-2222-333344445555}'; ALLUSERS = '1' } | Out-Null

            Get-SWInstallerInfo -Path $path -ErrorVariable problems | Out-Null

            $details = ($problems | ForEach-Object { '[{0}] {1}' -f $_.GetType().Name, $_ }) -join ' | '
            $problems.Count | Should -Be 0 -Because "no errors are expected. Errors: $details"
        }

        It 'records no errors for a valid <Kind> installer' -ForEach @(
            @{ Kind = 'Nsis' }
            @{ Kind = 'WixBurn' }
        ) {
            # Guards against internal exceptions leaking into -ErrorVariable, which
            # Select-Object -First does in Windows PowerShell 5.1.
            $file = New-SWTestInstaller -Kind $Kind -Directory $fixtures

            Get-SWInstallerInfo -Path $file.FullName -ErrorVariable problems | Out-Null

            $details = ($problems | ForEach-Object { '[{0}] {1}' -f $_.GetType().Name, $_ }) -join ' | '
            $problems.Count | Should -Be 0 -Because "no errors are expected. Errors: $details"
        }

        It 'writes an error for a missing file' {
            { Get-SWInstallerInfo -Path (Join-Path $fixtures 'missing.exe') -ErrorAction Stop } | Should -Throw
        }
    }
}
