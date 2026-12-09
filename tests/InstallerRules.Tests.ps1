BeforeDiscovery {
    $rulesPath = Join-Path $PSScriptRoot '../Silentwrap/Data/InstallerRules.psd1'
    $installerTypes = (Import-PowerShellDataFile -LiteralPath $rulesPath).InstallerTypes
    $ruleCases = foreach ($rule in $installerTypes) { @{ Id = $rule.Id; Rule = $rule } }
    $markerCases = foreach ($rule in $installerTypes) {
        foreach ($marker in $rule.Markers) { @{ Id = $rule.Id; Name = $marker.Name; Marker = $marker } }
    }
}

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../Silentwrap/Silentwrap.psd1') -Force
    $rules = Import-PowerShellDataFile -LiteralPath (Join-Path $PSScriptRoot '../Silentwrap/Data/InstallerRules.psd1')
}

AfterAll {
    Remove-Module -Name Silentwrap -ErrorAction SilentlyContinue
}

Describe 'InstallerRules.psd1' {
    It 'has schema version 1' {
        $rules.SchemaVersion | Should -Be 1
    }

    It 'has unique installer type Ids' {
        $ids = $rules.InstallerTypes.Id
        ($ids | Select-Object -Unique).Count | Should -Be $ids.Count
    }

    It 'covers the installer types planned for v0.1' {
        $rules.InstallerTypes.Id | Should -Be @('Msi', 'WixBurn', 'Nsis', 'InnoSetup', 'SevenZip', 'InstallShield')
    }

    Context 'Installer type <Id>' -ForEach $ruleCases {
        It 'has the required fields' {
            foreach ($key in @('Id', 'DisplayName', 'FileKind', 'Markers', 'InstallArguments', 'Documentation', 'Notes')) {
                $Rule.ContainsKey($key) | Should -BeTrue -Because "every rule needs '$key'"
            }
            $Rule.ContainsKey('UninstallArguments') | Should -BeTrue
            $Rule.FileKind | Should -BeIn @('Msi', 'Exe')
            $Rule.InstallArguments | Should -Not -BeNullOrEmpty
        }

        It 'links to the vendor documentation over HTTPS' {
            $Rule.Documentation | Should -Match '^https://[^\s]+$'
        }

        It 'has at least one High or Medium confidence marker' {
            @($Rule.Markers | Where-Object { $_.Confidence -in @('High', 'Medium') }).Count | Should -BeGreaterThan 0
        }

        It 'has install arguments with no command chaining or redirection' {
            foreach ($arguments in @($Rule.InstallArguments, $Rule.UninstallArguments)) {
                if ($arguments) {
                    $arguments | Should -Not -Match '[&|;<>`]|\$\('
                }
            }
        }
    }

    Context 'Marker <Name> of <Id>' -ForEach $markerCases {
        It 'has a known kind and confidence' {
            $Marker.Kind | Should -BeIn @('FileHeader', 'PeSection', 'Bytes')
            $Marker.Confidence | Should -BeIn @('High', 'Medium', 'Low')
        }

        It 'can be turned into bytes or a section name' {
            if ($Marker.Kind -eq 'PeSection') {
                $Marker.Value | Should -Match '^\.?[\w.]{1,8}$'
            }
            else {
                $bytes = InModuleScope Silentwrap -Parameters @{ Marker = $Marker } { ConvertTo-SWMarkerByte -Marker $Marker }
                $bytes.Length | Should -BeGreaterOrEqual 4
            }
        }
    }
}
