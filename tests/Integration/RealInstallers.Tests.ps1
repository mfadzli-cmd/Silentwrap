BeforeDiscovery {
    $installers = (Import-PowerShellDataFile -LiteralPath (Join-Path $PSScriptRoot 'RealInstallers.psd1')).Installers
}

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../Silentwrap/Silentwrap.psd1') -Force

    $onWindows = [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT
    $cache = $env:SILENTWRAP_TEST_CACHE
    if (-not $cache) {
        $cache = Join-Path ([System.IO.Path]::GetTempPath()) 'silentwrap-real-installers'
    }
    New-Item -ItemType Directory -Path $cache -Force | Out-Null

    function Get-TestInstaller {
        param([hashtable]$Installer)

        $name = [System.IO.Path]::GetFileName(([uri]$Installer.Url).AbsolutePath)
        $path = Join-Path $cache $name
        if (Test-Path -LiteralPath $path) {
            if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -eq $Installer.Sha256) {
                return $path
            }
            Remove-Item -LiteralPath $path -Force
        }

        $previousProgress = $ProgressPreference
        $ProgressPreference = 'SilentlyContinue'
        try {
            [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
            Invoke-WebRequest -Uri $Installer.Url -OutFile $path -UseBasicParsing
        }
        finally {
            $ProgressPreference = $previousProgress
        }

        $hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
        if ($hash -ne $Installer.Sha256) {
            Remove-Item -LiteralPath $path -Force
            throw "The download of $($Installer.Url) has SHA256 $hash, but $($Installer.Sha256) is pinned. The file was deleted."
        }
        return $path
    }
}

AfterAll {
    Remove-Module -Name Silentwrap -ErrorAction SilentlyContinue
}

Describe 'Detection of real installers' -Tag 'Integration' {
    Context '<Name>' -ForEach $installers {
        BeforeAll {
            $path = Get-TestInstaller -Installer @{ Url = $Url; Sha256 = $Sha256 }
            $result = Get-SWInstallerInfo -Path $path
        }

        It 'is detected as <ExpectedType>' {
            $result.InstallerType | Should -Be $ExpectedType
        }

        It 'shows the expected markers as evidence' {
            foreach ($marker in $Markers) {
                $result.Evidence.Marker | Should -Contain $marker
            }
        }

        It 'reads the ProductCode of an MSI' -Skip:($ExpectedType -ne 'Msi') {
            if (-not $onWindows) {
                Set-ItResult -Skipped -Because 'MSI tables can only be read on Windows'
                return
            }
            $result.Confidence | Should -Be 'High'
            $result.ProductCode | Should -Match '^\{[0-9A-F-]{36}\}$'
            $result.ProductVersion | Should -Not -BeNullOrEmpty
        }

        It 'reads the product name and version of an executable' -Skip:($ExpectedType -in @('Msi', 'Unknown')) {
            if (-not $onWindows) {
                Set-ItResult -Skipped -Because 'version resources of executables can only be read on Windows'
                return
            }
            $result.ProductVersion | Should -Not -BeNullOrEmpty
            $result.Publisher | Should -Not -BeNullOrEmpty
        }

        It 'prints the full result for the CI log' {
            $result | Format-List -Property * | Out-String | Write-Host
            ($result.Evidence | Format-Table -AutoSize | Out-String) | Write-Host
        }
    }
}
