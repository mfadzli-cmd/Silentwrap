# Checks the catalog against the live winget catalog: every app must have an
# installer Silentwrap can package, and a small one is downloaded, checked
# and identified. Needs the internet; set GITHUB_TOKEN (CI does) so the 60
# lookups an hour GitHub allows without one are not used up.
BeforeDiscovery {
    $apps = @((Import-PowerShellDataFile -LiteralPath (Join-Path $PSScriptRoot '../../Silentwrap/Data/Catalog.psd1')).Apps | ForEach-Object { @{ Id = $_.Id } })
}

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../Silentwrap/Silentwrap.psd1') -Force
    $savedHome = $env:SILENTWRAP_HOME
    $env:SILENTWRAP_HOME = Join-Path ([System.IO.Path]::GetTempPath()) ('silentwrap-catalog-' + [guid]::NewGuid().ToString('N'))
}

AfterAll {
    Remove-Item -LiteralPath $env:SILENTWRAP_HOME -Recurse -Force -ErrorAction SilentlyContinue
    $env:SILENTWRAP_HOME = $savedHome
    Remove-Module -Name Silentwrap -ErrorAction SilentlyContinue
}

Describe 'The live winget catalog' -Tag 'Integration' {
    It 'has a packageable installer for <Id>' -ForEach $apps {
        # GitHub's file server answers 503 or 429 when it's busy. Anything else is a real failure.
        foreach ($attempt in 1..7) {
            try {
                $installer = Get-SWCatalogInstaller -Id $Id -ErrorAction Stop
                break
            }
            catch {
                if ($attempt -eq 7 -or "$_" -notmatch '\b(503|429)\b') {
                    throw
                }
                Start-Sleep -Seconds (10 * $attempt)
            }
        }
        $installer.Version | Should -Not -BeNullOrEmpty
        $installer.InstallerKind | Should -BeIn @('Msi', 'Exe')
        $installer.InstallerUrl | Should -Match '^https://'
        $installer.Sha256 | Should -Match '^[0-9A-F]{64}$'
        [System.IO.Path]::GetExtension($installer.FileName) | Should -BeIn @('.msi', '.exe')
    }

    It 'downloads Notepad++ from the vendor, checks it and identifies it' {
        $file = Save-SWCatalogInstaller -Id 'Notepad++.Notepad++' -ErrorAction Stop
        $file.Verified | Should -BeTrue
        (Get-FileHash -LiteralPath $file.Path -Algorithm SHA256).Hash | Should -Be $file.Sha256
        (Get-SWInstallerInfo -Path $file.Path).InstallerType | Should -Not -Be 'Unknown'
    }

    It 'scans the apps on this machine' -Skip:(-not ($IsWindows -or $PSVersionTable.PSEdition -eq 'Desktop')) {
        { Get-SWInstalledApp -All -ErrorAction Stop } | Should -Not -Throw
        @(Get-SWInstalledApp -All).Count | Should -BeGreaterThan 0
    }
}
