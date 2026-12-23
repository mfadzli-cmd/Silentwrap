BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../Silentwrap/Silentwrap.psd1') -Force

    $fixtures = Join-Path ([System.IO.Path]::GetTempPath()) ('silentwrap-catalog-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $fixtures | Out-Null
    $savedHome = $env:SILENTWRAP_HOME

    # Trimmed copies of real winget-pkgs installer manifests.
    $script:VlcManifest = @'
# yaml-language-server: $schema=https://aka.ms/winget-manifest.installer.1.9.0.schema.json
PackageIdentifier: VideoLAN.VLC
PackageVersion: 3.0.21
Platform:
- Windows.Desktop
Scope: machine
InstallModes:
- interactive
- silent
InstallerSwitches:
  Silent: /S
UpgradeBehavior: install
FileExtensions:
- "264"
- 3g2
Installers:
- Architecture: x64
  InstallerType: nullsoft
  InstallerUrl: https://download.videolan.org/videolan/vlc/3.0.21/win64/vlc-3.0.21-win64.exe
  InstallerSha256: 9742689A50E96DDC04D80CEFF046B28DA2BEEFD617BE18166F8C5E715EC60C59
  AppsAndFeaturesEntries:
  - DisplayName: VLC media player
- Architecture: x86
  InstallerType: nullsoft
  InstallerUrl: https://download.videolan.org/videolan/vlc/3.0.21/win32/vlc-3.0.21-win32.exe
  InstallerSha256: 4BD03202BBFC2F4EB7F3C2C7E5A1E1C4E4B8B3BE5C1A6F1F7C3E1E4B9B0D4A5C
ManifestType: installer
ManifestVersion: 1.9.0
'@

    $script:SevenZipManifest = @'
PackageIdentifier: 7zip.7zip
PackageVersion: '24.08'
Scope: machine
ReleaseNotes: |-
  First line
  Second line
Installers:
- Architecture: x64
  InstallerType: exe
  InstallerUrl: https://www.7-zip.org/a/7z2408-x64.exe
  InstallerSha256: 67CB9D3452C9DD974B04F4A5FD842DBCBA8184F2344FF72E3662D7CDB68B099B
  InstallerSwitches:
    Silent: /S
    InstallLocation: /D="<INSTALLPATH>"
  ProductCode: 7-Zip
- Architecture: x64
  InstallerType: wix
  InstallerUrl: https://www.7-zip.org/a/7z2408-x64.msi
  InstallerSha256: 98330E7E6DB3507B444D576DC437A9AC4D82333A88A6BB6EF36A91FE3D85FA92
  ProductCode: '{23170F69-40C1-2702-2408-000001000000}'
  AppsAndFeaturesEntries:
  - DisplayName: 7-Zip 24.08 (x64 edition)
    DisplayVersion: 24.08.00.0
    UpgradeCode: '{23170F69-40C1-2702-0000-000004000000}'
- Architecture: arm64
  InstallerType: exe
  InstallerUrl: https://www.7-zip.org/a/7z2408-arm64.exe
  InstallerSha256: 52D721A9A346BD25E055A54C11F06668B1876A6E0BE2C7A08A8E5B854BF75C68
- Architecture: x64
  InstallerType: msix
  InstallerUrl: https://www.7-zip.org/a/7z.msix
  InstallerSha256: 1111111111111111111111111111111111111111111111111111111111111111
ManifestType: installer
'@
}

AfterAll {
    $env:SILENTWRAP_HOME = $savedHome
    Remove-Item -LiteralPath $fixtures -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Module -Name Silentwrap -ErrorAction SilentlyContinue
}

Describe 'The catalog file' {
    BeforeAll {
        $apps = InModuleScope Silentwrap { Get-SWCatalogData }
    }

    It 'has apps' {
        $apps.Count | Should -BeGreaterThan 20
    }

    It 'gives every app an Id, Name, Publisher, Category and Match' {
        foreach ($app in $apps) {
            foreach ($field in @('Id', 'Name', 'Publisher', 'Category', 'Match')) {
                $app.ContainsKey($field) | Should -BeTrue -Because "$($app.Id) needs $field"
                [string]$app[$field] | Should -Not -BeNullOrEmpty -Because "$($app.Id) needs $field"
            }
        }
    }

    It 'has each winget identifier once' {
        $ids = @($apps | ForEach-Object { $_.Id })
        @($ids | Select-Object -Unique).Count | Should -Be $ids.Count
    }

    It 'has valid regular expressions and preferences' {
        foreach ($app in $apps) {
            { [regex]::new($app.Match) } | Should -Not -Throw
            if ($app.ContainsKey('Exclude')) {
                { [regex]::new($app.Exclude) } | Should -Not -Throw
            }
            if ($app.ContainsKey('Prefer')) {
                $app.Prefer | Should -BeIn @('Msi', 'Exe')
            }
        }
    }

    It 'gives every identifier a folder in winget-pkgs' {
        foreach ($app in $apps) {
            $folder = InModuleScope Silentwrap -Parameters @{ Id = $app.Id } { param($Id) Get-SWWingetManifestPath -Id $Id }
            $folder | Should -Match '^manifests/[0-9a-z]/'
        }
    }
}

Describe 'Get-SWCatalogApp' {
    BeforeEach {
        $env:SILENTWRAP_HOME = Join-Path $fixtures ('home-' + [guid]::NewGuid().ToString('N'))
    }

    It 'lists the catalog' {
        $all = @(Get-SWCatalogApp)
        $all.Count | Should -BeGreaterThan 20
        $all[0].PSObject.TypeNames | Should -Contain 'Silentwrap.CatalogApp'
    }

    It 'finds apps by name or identifier, with wildcards' {
        (Get-SWCatalogApp -Name '*vlc*').Id | Should -Be 'VideoLAN.VLC'
        (Get-SWCatalogApp -Name '7zip.*').Name | Should -Be '7-Zip'
    }

    It 'filters by category' {
        $browsers = @(Get-SWCatalogApp -Category 'Browsers')
        $browsers.Count | Should -BeGreaterThan 1
        @($browsers | Where-Object { $_.Category -ne 'Browsers' }).Count | Should -Be 0
    }
}

Describe 'ConvertFrom-SWWingetYaml' {
    It 'reads scalars, lists and nested mappings' {
        $manifest = InModuleScope Silentwrap -Parameters @{ Yaml = $VlcManifest } { param($Yaml) ConvertFrom-SWWingetYaml -Yaml $Yaml }
        $manifest.PackageIdentifier | Should -Be 'VideoLAN.VLC'
        $manifest.PackageVersion | Should -Be '3.0.21'
        $manifest.Scope | Should -Be 'machine'
        $manifest.InstallModes | Should -Be @('interactive', 'silent')
        $manifest.InstallerSwitches.Silent | Should -Be '/S'
        $manifest.FileExtensions | Should -Be @('264', '3g2')
        @($manifest.Installers).Count | Should -Be 2
        $manifest.Installers[0].Architecture | Should -Be 'x64'
        $manifest.Installers[0].InstallerUrl | Should -Be 'https://download.videolan.org/videolan/vlc/3.0.21/win64/vlc-3.0.21-win64.exe'
        $manifest.Installers[0].AppsAndFeaturesEntries[0].DisplayName | Should -Be 'VLC media player'
        $manifest.ManifestType | Should -Be 'installer'
    }

    It 'reads quoted values, block text and values with quotes inside' {
        $manifest = InModuleScope Silentwrap -Parameters @{ Yaml = $SevenZipManifest } { param($Yaml) ConvertFrom-SWWingetYaml -Yaml $Yaml }
        $manifest.PackageVersion | Should -Be '24.08'
        $manifest.ReleaseNotes | Should -Be "First line`nSecond line"
        $manifest.Installers[0].InstallerSwitches.InstallLocation | Should -Be '/D="<INSTALLPATH>"'
        $manifest.Installers[1].ProductCode | Should -Be '{23170F69-40C1-2702-2408-000001000000}'
        $manifest.Installers[1].AppsAndFeaturesEntries[0].DisplayVersion | Should -Be '24.08.00.0'
        $manifest.Installers[1].AppsAndFeaturesEntries[0].UpgradeCode | Should -Be '{23170F69-40C1-2702-0000-000004000000}'
        @($manifest.Installers).Count | Should -Be 4
    }

    It 'reads Windows line endings' {
        $crlf = $VlcManifest -replace "`r?`n", "`r`n"
        $manifest = InModuleScope Silentwrap -Parameters @{ Yaml = $crlf } { param($Yaml) ConvertFrom-SWWingetYaml -Yaml $Yaml }
        $manifest.PackageVersion | Should -Be '3.0.21'
        $manifest.Installers[1].Architecture | Should -Be 'x86'
    }
}

Describe 'Version comparison' {
    It 'compares <Version> with <Other> as <Expected>' -ForEach @(
        @{ Version = '3.0.18'; Other = '3.0.21'; Expected = -1 }
        @{ Version = '24.08'; Other = '24.08'; Expected = 0 }
        @{ Version = '8.7'; Other = '8.7.0.0'; Expected = 0 }
        @{ Version = '131.0.6778.86'; Other = '131.0.6778.109'; Expected = -1 }
        @{ Version = '10.0'; Other = '9.9'; Expected = 1 }
        @{ Version = '6.2.11 (50592)'; Other = '6.2.11.50592'; Expected = 0 }
    ) {
        InModuleScope Silentwrap -Parameters @{ Version = $Version; Other = $Other } { param($Version, $Other) Compare-SWVersion -Version $Version -Other $Other } | Should -Be $Expected
    }

    It 'gives $null when a version has no numbers' {
        InModuleScope Silentwrap { Compare-SWVersion -Version 'latest' -Other '1.0' } | Should -BeNullOrEmpty
    }

    It 'sorts versions newest first, numbers not text' {
        $sorted = @(InModuleScope Silentwrap { Sort-SWVersionDescending -Version @('9.1', '10.0', '3.0.21', '10.0.1', '2.0') })
        $sorted | Should -Be @('10.0.1', '10.0', '9.1', '3.0.21', '2.0')
    }
}

Describe 'Select-SWWingetInstaller' {
    BeforeAll {
        $sevenZip = InModuleScope Silentwrap -Parameters @{ Yaml = $SevenZipManifest } { param($Yaml) ConvertFrom-SWWingetYaml -Yaml $Yaml }
        $vlc = InModuleScope Silentwrap -Parameters @{ Yaml = $VlcManifest } { param($Yaml) ConvertFrom-SWWingetYaml -Yaml $Yaml }
    }

    It 'prefers an MSI of the requested architecture' {
        $installer = InModuleScope Silentwrap -Parameters @{ Manifest = $sevenZip } { param($Manifest) Select-SWWingetInstaller -Manifest $Manifest -Architecture x64 }
        $installer.InstallerType | Should -Be 'wix'
        $installer.Kind | Should -Be 'Msi'
    }

    It 'takes the .exe when the catalog prefers it' {
        $installer = InModuleScope Silentwrap -Parameters @{ Manifest = $sevenZip } { param($Manifest) Select-SWWingetInstaller -Manifest $Manifest -Architecture x64 -Prefer Exe }
        $installer.InstallerType | Should -Be 'exe'
        $installer.InstallerSwitches.Silent | Should -Be '/S'
    }

    It 'applies the manifest''s top-level values to each installer' {
        $installer = InModuleScope Silentwrap -Parameters @{ Manifest = $vlc } { param($Manifest) Select-SWWingetInstaller -Manifest $Manifest -Architecture x86 }
        $installer.Architecture | Should -Be 'x86'
        $installer.Scope | Should -Be 'machine'
        $installer.InstallerSwitches.Silent | Should -Be '/S'
    }

    It 'never picks MSIX, zip or portable installers' {
        $manifest = @{ Installers = @(@{ Architecture = 'x64'; InstallerType = 'msix'; InstallerUrl = 'https://example.com/a.msix'; InstallerSha256 = ('A' * 64) }) }
        InModuleScope Silentwrap -Parameters @{ Manifest = $manifest } { param($Manifest) Select-SWWingetInstaller -Manifest $Manifest } | Should -BeNullOrEmpty
    }

    It 'prefers a machine-wide installer to a per-user one' {
        $manifest = @{ Installers = @(
                @{ Architecture = 'x64'; InstallerType = 'exe'; Scope = 'user'; InstallerUrl = 'https://example.com/user.exe'; InstallerSha256 = ('A' * 64) }
                @{ Architecture = 'x86'; InstallerType = 'exe'; Scope = 'machine'; InstallerUrl = 'https://example.com/machine.exe'; InstallerSha256 = ('B' * 64) }
            )
        }
        (InModuleScope Silentwrap -Parameters @{ Manifest = $manifest } { param($Manifest) Select-SWWingetInstaller -Manifest $Manifest }).InstallerUrl | Should -Be 'https://example.com/machine.exe'
    }

    It 'prefers English (United States) where installers differ by language' {
        $manifest = @{ Installers = @(
                @{ Architecture = 'x64'; InstallerType = 'exe'; InstallerLocale = 'cs'; InstallerUrl = 'https://example.com/cs.exe'; InstallerSha256 = ('A' * 64) }
                @{ Architecture = 'x64'; InstallerType = 'exe'; InstallerLocale = 'en-US'; InstallerUrl = 'https://example.com/en.exe'; InstallerSha256 = ('B' * 64) }
            )
        }
        (InModuleScope Silentwrap -Parameters @{ Manifest = $manifest } { param($Manifest) Select-SWWingetInstaller -Manifest $Manifest }).InstallerUrl | Should -Be 'https://example.com/en.exe'
    }

    It 'skips installers without an https address or a SHA-256' {
        $manifest = @{ Installers = @(
                @{ Architecture = 'x64'; InstallerType = 'exe'; InstallerUrl = 'http://example.com/a.exe'; InstallerSha256 = ('A' * 64) }
                @{ Architecture = 'x64'; InstallerType = 'exe'; InstallerUrl = 'https://example.com/b.exe' }
            )
        }
        InModuleScope Silentwrap -Parameters @{ Manifest = $manifest } { param($Manifest) Select-SWWingetInstaller -Manifest $Manifest } | Should -BeNullOrEmpty
    }
}

Describe 'Get-SWWingetVersion' {
    It 'lists only version folders, newest first' {
        Mock -ModuleName Silentwrap Invoke-SWCatalogWebRequest {
            $items = @(
                @{ name = '8.0.10'; type = 'dir' }, @{ name = 'x64'; type = 'dir' }, @{ name = 'Preview'; type = 'dir' },
                @{ name = '8.0.11'; type = 'dir' }, @{ name = 'arm64'; type = 'dir' }, @{ name = 'README.md'; type = 'file' }
            )
            [pscustomobject]@{ StatusCode = 200; Content = ($items | ConvertTo-Json) }
        }
        $versions = @(InModuleScope Silentwrap { Get-SWWingetVersion -Id 'Microsoft.DotNet.DesktopRuntime.8' })
        $versions | Should -Be @('8.0.11', '8.0.10')
    }
}

Describe 'Get-SWCatalogFileName' {
    It 'keeps the vendor''s file name' {
        InModuleScope Silentwrap { Get-SWCatalogFileName -Url 'https://example.com/pub/Firefox%20Setup%20133.0.exe' -Id 'Mozilla.Firefox' -Version '133.0' -Kind Exe } | Should -Be 'Firefox Setup 133.0.exe'
    }

    It 'names the file after the app when the address has no file name' {
        InModuleScope Silentwrap { Get-SWCatalogFileName -Url 'https://example.com/download?product=app&os=win' -Id 'Contoso.App' -Version '1.2' -Kind Msi } | Should -Be 'Contoso.App-1.2.msi'
    }
}

Describe 'Get-SWCatalogInstaller' {
    BeforeEach {
        $env:SILENTWRAP_HOME = Join-Path $fixtures ('home-' + [guid]::NewGuid().ToString('N'))
        Mock -ModuleName Silentwrap Get-SWWingetVersion { '3.0.22'; '3.0.21' }
        Mock -ModuleName Silentwrap Invoke-SWCatalogWebRequest {
            if ($Uri -like '*/3.0.21/VideoLAN.VLC.installer.yaml') {
                return [pscustomobject]@{ StatusCode = 200; Content = $VlcManifest }
            }
            return [pscustomobject]@{ StatusCode = 404; Content = $null }
        }
    }

    It 'finds the newest version with an installer manifest' {
        $installer = Get-SWCatalogInstaller -Id 'VideoLAN.VLC'
        $installer.PSObject.TypeNames | Should -Contain 'Silentwrap.CatalogInstaller'
        $installer.Version | Should -Be '3.0.21'
        $installer.Name | Should -Be 'VLC media player'
        $installer.Architecture | Should -Be 'x64'
        $installer.InstallerKind | Should -Be 'Exe'
        $installer.WingetInstallerType | Should -Be 'nullsoft'
        $installer.FileName | Should -Be 'vlc-3.0.21-win64.exe'
        $installer.SilentArguments | Should -Be '/S'
        $installer.Sha256 | Should -Be '9742689A50E96DDC04D80CEFF046B28DA2BEEFD617BE18166F8C5E715EC60C59'
        $installer.ManifestUrl | Should -Match '^https://github\.com/microsoft/winget-pkgs/blob/master/manifests/v/VideoLAN/VLC/3\.0\.21/'
    }

    It 'reuses a recent lookup instead of asking GitHub again' {
        Get-SWCatalogInstaller -Id 'VideoLAN.VLC' | Out-Null
        Get-SWCatalogInstaller -Id 'VideoLAN.VLC' | Out-Null
        Should -Invoke -ModuleName Silentwrap Get-SWWingetVersion -Times 1 -Exactly
        (Get-SWCatalogApp -Name 'VLC*').LatestVersion | Should -Be '3.0.21'
    }

    It 'asks again with -Refresh' {
        Get-SWCatalogInstaller -Id 'VideoLAN.VLC' | Out-Null
        Get-SWCatalogInstaller -Id 'VideoLAN.VLC' -Refresh | Out-Null
        Should -Invoke -ModuleName Silentwrap Get-SWWingetVersion -Times 2 -Exactly
    }

    It 'writes an error when there is no usable installer' {
        Mock -ModuleName Silentwrap Invoke-SWCatalogWebRequest {
            [pscustomobject]@{ StatusCode = 200; Content = "PackageIdentifier: VideoLAN.VLC`nPackageVersion: 3.0.22`nInstallers:`n- Architecture: x64`n  InstallerType: msix`n  InstallerUrl: https://example.com/a.msix`n  InstallerSha256: $('A' * 64)`n" }
        }
        $problem = $null
        Get-SWCatalogInstaller -Id 'VideoLAN.VLC' -ErrorAction SilentlyContinue -ErrorVariable problem | Should -BeNullOrEmpty
        "$problem" | Should -Match 'no \.msi or \.exe installer'
    }
}

Describe 'Save-SWCatalogInstaller' {
    BeforeAll {
        $content = 'not a real installer'
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($content)
        $sha = [System.BitConverter]::ToString([System.Security.Cryptography.SHA256]::Create().ComputeHash($bytes)).Replace('-', '')
    }

    BeforeEach {
        $env:SILENTWRAP_HOME = Join-Path $fixtures ('home-' + [guid]::NewGuid().ToString('N'))
        $installer = [pscustomobject]@{
            Id = 'Contoso.App'; Name = 'Contoso App'; Publisher = 'Contoso'; Version = '1.2.3'; Architecture = 'x64'
            InstallerKind = 'Exe'; InstallerUrl = 'https://example.com/setup.exe'; Sha256 = $sha; FileName = 'setup.exe'
            SilentArguments = '/S'; ManifestUrl = 'https://github.com/microsoft/winget-pkgs/blob/master/x'; Notes = @()
        }
        Mock -ModuleName Silentwrap Invoke-SWCatalogWebRequest -ParameterFilter { $OutFile } {
            [System.IO.File]::WriteAllText($OutFile, 'not a real installer')
            [pscustomobject]@{ StatusCode = 200; Content = $null }
        }
    }

    It 'downloads the installer and checks its SHA-256' {
        $file = $installer | Save-SWCatalogInstaller
        $file.PSObject.TypeNames | Should -Contain 'Silentwrap.CatalogDownload'
        $file.Verified | Should -BeTrue
        $file.Path | Should -Match 'Downloads[\\/]Contoso\.App[\\/]1\.2\.3-x64[\\/]setup\.exe$'
        Test-Path -LiteralPath $file.Path | Should -BeTrue
        $file.SilentArguments | Should -Be '/S'
    }

    It 'reuses a download that is already there' {
        $installer | Save-SWCatalogInstaller | Out-Null
        $installer | Save-SWCatalogInstaller | Out-Null
        Should -Invoke -ModuleName Silentwrap Invoke-SWCatalogWebRequest -Times 1 -Exactly
    }

    It 'deletes a download whose SHA-256 does not match, and stops' {
        $installer.Sha256 = 'A' * 64
        $problem = $null
        $installer | Save-SWCatalogInstaller -DestinationPath (Join-Path $fixtures 'mismatch') -ErrorAction SilentlyContinue -ErrorVariable problem | Should -BeNullOrEmpty
        "$problem" | Should -Match 'SHA-256'
        @(Get-ChildItem -LiteralPath (Join-Path $fixtures 'mismatch') -File).Count | Should -Be 0
    }

    It 'refuses an address that is not https' {
        $installer.InstallerUrl = 'http://example.com/setup.exe'
        $problem = $null
        $installer | Save-SWCatalogInstaller -ErrorAction SilentlyContinue -ErrorVariable problem | Should -BeNullOrEmpty
        "$problem" | Should -Match 'https'
        Should -Invoke -ModuleName Silentwrap Invoke-SWCatalogWebRequest -Times 0 -Exactly
    }

    It 'explains that an app outside the catalog can''t be downloaded' {
        $problem = $null
        [pscustomobject]@{ Name = 'Inhouse'; CatalogId = ''; Status = 'Not in catalog' } | Save-SWCatalogInstaller -ErrorAction SilentlyContinue -ErrorVariable problem | Should -BeNullOrEmpty
        "$problem" | Should -Match 'not in the catalog'
    }
}

Describe 'Get-SWInstalledApp' {
    BeforeEach {
        $env:SILENTWRAP_HOME = Join-Path $fixtures ('home-' + [guid]::NewGuid().ToString('N'))
        Mock -ModuleName Silentwrap Test-SWIsWindows { $true }
        Mock -ModuleName Silentwrap Get-SWUninstallEntry {
            [pscustomobject]@{ DisplayName = 'VLC media player'; DisplayVersion = '3.0.18'; Publisher = 'VideoLAN'; Scope = 'Machine'; Bits = '64-bit' }
            [pscustomobject]@{ DisplayName = '7-Zip 24.08 (x64)'; DisplayVersion = '24.08'; Publisher = 'Igor Pavlov'; Scope = 'Machine'; Bits = '64-bit' }
            [pscustomobject]@{ DisplayName = 'Mozilla Firefox ESR (x64 en-US)'; DisplayVersion = '115.0'; Publisher = 'Mozilla'; Scope = 'Machine'; Bits = '64-bit' }
            [pscustomobject]@{ DisplayName = 'Contoso Inhouse'; DisplayVersion = '1.0'; Publisher = 'Contoso'; Scope = 'User'; Bits = '' }
        }
        Mock -ModuleName Silentwrap Get-SWCatalogInstaller {
            $versions = @{ 'VideoLAN.VLC' = '3.0.21'; '7zip.7zip' = '24.08' }
            [pscustomobject]@{ Id = $Id; Version = $versions[$Id]; DisplayVersion = '' }
        }
    }

    It 'finds the catalog apps on this PC without looking anything up' {
        $apps = @(Get-SWInstalledApp)
        $apps.Count | Should -Be 2
        $apps.CatalogId | Should -Contain 'VideoLAN.VLC'
        $apps.CatalogId | Should -Contain '7zip.7zip'
        @($apps | Where-Object { $_.Status -ne 'Not checked' }).Count | Should -Be 0
        Should -Invoke -ModuleName Silentwrap Get-SWCatalogInstaller -Times 0 -Exactly
    }

    It 'leaves out a channel the catalog excludes, such as Firefox ESR' {
        (Get-SWInstalledApp).CatalogId | Should -Not -Contain 'Mozilla.Firefox'
    }

    It 'suggests updates with -CheckLatest, the updates first' {
        $apps = @(Get-SWInstalledApp -CheckLatest)
        $apps[0].CatalogId | Should -Be 'VideoLAN.VLC'
        $apps[0].Status | Should -Be 'Update available'
        $apps[0].LatestVersion | Should -Be '3.0.21'
        ($apps | Where-Object CatalogId -eq '7zip.7zip').Status | Should -Be 'Up to date'
        $apps[0].PSObject.TypeNames | Should -Contain 'Silentwrap.InstalledApp'
    }

    It 'stops looking up after GitHub''s rate limit' {
        # SilentlyContinue: the test run's Stop preference would otherwise reach the mock.
        Mock -ModuleName Silentwrap Get-SWCatalogInstaller { Write-Error -Message 'GitHub''s limit of 60 lookups an hour from this computer has been reached.' -ErrorAction SilentlyContinue }
        $apps = @(Get-SWInstalledApp -CheckLatest)
        @($apps | Where-Object { $_.Status -eq 'Lookup failed' }).Count | Should -Be 2
        Should -Invoke -ModuleName Silentwrap Get-SWCatalogInstaller -Times 1 -Exactly
    }

    It 'lists the other apps with -All' {
        $other = @(Get-SWInstalledApp -All | Where-Object { $_.Status -eq 'Not in catalog' })
        $other.Name | Should -Contain 'Contoso Inhouse'
        $other.Name | Should -Contain 'Mozilla Firefox ESR (x64 en-US)'
    }

    It 'pipes into Save-SWCatalogInstaller by its catalog identifier' {
        $app = Get-SWInstalledApp | Where-Object CatalogId -eq 'VideoLAN.VLC'
        $app.Id | Should -Be 'VideoLAN.VLC'
    }
}

Describe 'The App catalog tab' {
    It 'names in the XAML every control the catalog code uses' {
        [xml]$xaml = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../Silentwrap/Gui/MainWindow.xaml') -Raw
        $names = @($xaml.SelectNodes('//*') | ForEach-Object { $_.GetAttribute('Name', 'http://schemas.microsoft.com/winfx/2006/xaml') } | Where-Object { $_ })
        $code = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../Silentwrap/Private/Invoke-SWGuiCatalog.ps1') -Raw
        $used = @([regex]::Matches($code, '(?:\$c|Controls)\.([A-Z]\w+)') | ForEach-Object { $_.Groups[1].Value }) | Sort-Object -Unique

        $used.Count | Should -BeGreaterThan 10
        foreach ($name in $used) {
            $names | Should -Contain $name -Because "the catalog code uses the control '$name'"
        }
    }
}
