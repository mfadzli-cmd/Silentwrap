BeforeAll {
    # The harness defines its functions without running when it is dot-sourced.
    . (Join-Path $PSScriptRoot '../Silentwrap/Harness/Invoke-SWHarness.ps1')

    function New-Entry {
        param(
            [string]$KeyName,
            [string]$DisplayName,
            [string]$DisplayVersion = '1.0',
            [string]$Hive = 'HKLM',
            [string]$View = '64',
            $SystemComponent = $null
        )
        [pscustomobject]@{
            Id              = '{0}|{1}|{2}' -f $Hive, $View, $KeyName
            Hive            = $Hive
            View            = $View
            KeyName         = $KeyName
            DisplayName     = $DisplayName
            DisplayVersion  = $DisplayVersion
            Publisher       = 'Contoso'
            SystemComponent = $SystemComponent
        }
    }
}

Describe 'Compare-SWUninstallSnapshot' {
    It 'returns only the entries that are new' {
        $old = New-Entry -KeyName 'Old' -DisplayName 'Old App'
        $new = New-Entry -KeyName 'New' -DisplayName 'New App'

        $added = Compare-SWUninstallSnapshot -Before @($old) -After @($old, $new)

        $added.KeyName | Should -Be @('New')
    }

    It 'treats the same key in another registry view as new' {
        $before = New-Entry -KeyName 'App' -DisplayName 'App' -View '64'
        $after = New-Entry -KeyName 'App' -DisplayName 'App' -View '32'

        (Compare-SWUninstallSnapshot -Before @($before) -After @($before, $after)).View | Should -Be @('32')
    }
}

Describe 'Select-SWObservedApp' {
    It 'picks the only visible machine-wide entry' {
        $result = Select-SWObservedApp -Added @(New-Entry -KeyName 'Notepad++' -DisplayName 'Notepad++ (64-bit x64)') -ExpectedName 'Notepad++'

        $result.Entry.DisplayName | Should -Be 'Notepad++ (64-bit x64)'
    }

    It 'skips hidden entries, such as the MSIs inside a bundle' {
        $added = @(
            New-Entry -KeyName '{bundle}' -DisplayName 'Contoso Tools'
            New-Entry -KeyName '{msi}' -DisplayName 'Contoso Tools Core' -SystemComponent 1
        )

        (Select-SWObservedApp -Added $added -ExpectedName 'Something else').Entry.KeyName | Should -Be '{bundle}'
    }

    It 'uses the expected name when several entries were added (<Case>)' -ForEach @(
        @{ Case = 'exact'; Expected = 'Contoso App'; Want = 'A' }
        @{ Case = 'starts with'; Expected = 'Contoso Hel'; Want = 'B' }
        @{ Case = 'contains'; Expected = 'Helper'; Want = 'B' }
    ) {
        $added = @(
            New-Entry -KeyName 'A' -DisplayName 'Contoso App'
            New-Entry -KeyName 'B' -DisplayName 'Contoso Helper'
        )

        (Select-SWObservedApp -Added $added -ExpectedName $Expected).Entry.KeyName | Should -Be $Want
    }

    It 'explains when several entries match nothing' {
        $added = @(
            New-Entry -KeyName 'A' -DisplayName 'First Thing'
            New-Entry -KeyName 'B' -DisplayName 'Second Thing'
        )

        $result = Select-SWObservedApp -Added $added -ExpectedName 'Contoso'

        $result.Entry | Should -BeNullOrEmpty
        $result.Reason | Should -Match 'First Thing; Second Thing'
    }

    It 'explains a per-user install' {
        $result = Select-SWObservedApp -Added @(New-Entry -KeyName 'App' -DisplayName 'App' -Hive 'HKCU' -View 'User') -ExpectedName 'App'

        $result.Entry | Should -BeNullOrEmpty
        $result.Reason | Should -Match 'per-user install'
    }

    It 'explains when nothing was added' {
        (Select-SWObservedApp -Added @() -ExpectedName 'App').Reason | Should -Match 'no visible entry'
    }
}

Describe 'ConvertTo-SWDetectionRule' {
    It 'makes a version rule for a 64-bit entry' {
        $rule = ConvertTo-SWDetectionRule -Entry (New-Entry -KeyName 'Notepad++' -DisplayName 'Notepad++' -DisplayVersion '8.9.9.1')

        $rule.Type | Should -Be 'Registry'
        $rule.Hive | Should -Be 'HKEY_LOCAL_MACHINE'
        $rule.KeyPath | Should -Be 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Notepad++'
        $rule.Check32BitOn64System | Should -BeFalse
        $rule.ValueName | Should -Be 'DisplayVersion'
        $rule.Operator | Should -Be 'VersionGreaterThanOrEqual'
        $rule.Value | Should -Be '8.9.9.1'
    }

    It 'marks a 32-bit entry for the 32-bit registry view' {
        (ConvertTo-SWDetectionRule -Entry (New-Entry -KeyName 'App' -DisplayName 'App' -View '32')).Check32BitOn64System | Should -BeTrue
    }

    It 'falls back to "key exists" when the version is not a number' {
        $rule = ConvertTo-SWDetectionRule -Entry (New-Entry -KeyName 'App' -DisplayName 'App' -DisplayVersion '2024 R2')

        $rule.Operator | Should -Be 'Exists'
        $rule.ValueName | Should -BeNullOrEmpty
    }
}

Describe 'Test-SWDetectionRule' {
    BeforeAll {
        $snapshot = @(
            New-Entry -KeyName '{11111111-2222-3333-4444-555555555555}' -DisplayName 'MSI App'
            New-Entry -KeyName 'Exe App' -DisplayName 'Exe App' -DisplayVersion '2.5.0' -View '32'
        )
    }

    It 'finds an MSI by ProductCode' {
        Test-SWDetectionRule -Rule @{ Type = 'MsiProductCode'; ProductCode = '{11111111-2222-3333-4444-555555555555}' } -Snapshot $snapshot | Should -BeTrue
        Test-SWDetectionRule -Rule @{ Type = 'MsiProductCode'; ProductCode = '{99999999-2222-3333-4444-555555555555}' } -Snapshot $snapshot | Should -BeFalse
    }

    It 'returns <Expected> for version <Version> in the <View>-bit view' -ForEach @(
        @{ Version = '2.5.0'; View = $true; Expected = $true }
        @{ Version = '2.4'; View = $true; Expected = $true }
        @{ Version = '2.6'; View = $true; Expected = $false }
        @{ Version = '2.5.0'; View = $false; Expected = $false }
    ) {
        $rule = @{ Type = 'Registry'; KeyPath = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Exe App'; Check32BitOn64System = $View; Operator = 'VersionGreaterThanOrEqual'; Value = $Version }

        Test-SWDetectionRule -Rule $rule -Snapshot $snapshot | Should -Be $Expected
    }

    It 'checks that a key exists' {
        $rule = @{ Type = 'Registry'; KeyPath = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Exe App'; Check32BitOn64System = $true; Operator = 'Exists' }

        Test-SWDetectionRule -Rule $rule -Snapshot $snapshot | Should -BeTrue
        Test-SWDetectionRule -Rule $rule -Snapshot @() | Should -BeFalse
    }

    It 'works with the rule ConvertTo-SWDetectionRule makes (an ordered dictionary)' {
        $rule = ConvertTo-SWDetectionRule -Entry (New-Entry -KeyName 'Exe App' -DisplayName 'Exe App' -DisplayVersion '2.5.0' -View '32')

        Test-SWDetectionRule -Rule $rule -Snapshot $snapshot | Should -BeTrue
        Test-SWDetectionRule -Rule $rule -Snapshot @() | Should -BeFalse
    }

    It 'works with a rule read back from JSON' {
        $rule = '{"Type":"Registry","KeyPath":"SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\Exe App","Check32BitOn64System":true,"Operator":"VersionGreaterThanOrEqual","Value":"2.5.0"}' | ConvertFrom-Json

        Test-SWDetectionRule -Rule $rule -Snapshot $snapshot | Should -BeTrue
    }

    It 'refuses an unknown rule type' {
        { Test-SWDetectionRule -Rule @{ Type = 'Script' } -Snapshot $snapshot } | Should -Throw '*Unknown detection rule type*'
    }
}

Describe 'Get-SWExitOutcome' {
    It 'maps exit code <Code> to <Outcome>' -ForEach @(
        @{ Code = 0; Outcome = 'Success' }
        @{ Code = 1707; Outcome = 'Success' }
        @{ Code = 3010; Outcome = 'SuccessRebootRequired' }
        @{ Code = 1641; Outcome = 'SuccessRebootRequired' }
        @{ Code = 1618; Outcome = 'Retry' }
        @{ Code = 60001; Outcome = 'Failed' }
        @{ Code = 1603; Outcome = 'Failed' }
    ) {
        Get-SWExitOutcome -ExitCode $Code -TimedOut $false | Should -Be $Outcome
    }

    It 'reports a time-out' {
        Get-SWExitOutcome -ExitCode $null -TimedOut $true | Should -Be 'TimedOut'
    }
}

Describe 'ConvertTo-SWVersion' {
    It 'reads <Text> as <Expected>' -ForEach @(
        @{ Text = '8.9.9.1'; Expected = '8.9.9.1' }
        @{ Text = '26.06'; Expected = '26.6' }
        @{ Text = ' 5 '; Expected = '5.0' }
    ) {
        (ConvertTo-SWVersion $Text).ToString() | Should -Be $Expected
    }

    It 'returns nothing for <Text>' -ForEach @(
        @{ Text = '2024 R2' }
        @{ Text = '1.2.3.4.5' }
        @{ Text = '' }
    ) {
        ConvertTo-SWVersion $Text | Should -BeNullOrEmpty
    }
}

Describe 'Invoke-SWUninstallNameCorrection' {
    BeforeAll {
        # Test-SWPackage copies these next to the harness; here they come from the module folder.
        . (Join-Path $PSScriptRoot '../Silentwrap/Private/ConvertTo-SWPSLiteral.ps1')
        . (Join-Path $PSScriptRoot '../Silentwrap/Private/ConvertTo-SWRenamedUninstall.ps1')
    }

    BeforeEach {
        $work = Join-Path ([System.IO.Path]::GetTempPath()) ('silentwrap-work-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $work | Out-Null
        $scriptPath = Join-Path $work 'Invoke-AppDeployToolkit.ps1'
    }

    AfterEach {
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'renames the uninstall in the work copy and returns the hash of the script' {
        $text = "function Uninstall-ADTDeployment {`r`n    Uninstall-ADTApplication -Name 'Contoso Editor' -NameMatch Exact -ApplicationType EXE`r`n}`r`n"
        [System.IO.File]::WriteAllText($scriptPath, $text)

        $correction = Invoke-SWUninstallNameCorrection -WorkPath $work -From 'Contoso Editor' -DisplayName "Contoso Editor (64-bit) 'x'"

        $correction.Error | Should -BeNullOrEmpty
        $correction.From | Should -Be 'Contoso Editor'
        $correction.To | Should -Be "Contoso Editor (64-bit) 'x'"
        $correction.ScriptSha256 | Should -Be (Get-FileHash -LiteralPath $scriptPath -Algorithm SHA256).Hash
        [System.IO.File]::ReadAllText($scriptPath) | Should -Match ([regex]::Escape("-Name 'Contoso Editor (64-bit) ''x''' -NameMatch Exact"))
    }

    It 'returns the problem instead of throwing' {
        [System.IO.File]::WriteAllText($scriptPath, "Write-Output 'no deployment functions'`r`n")

        $correction = Invoke-SWUninstallNameCorrection -WorkPath $work -From 'A' -DisplayName 'B'

        $correction.Error | Should -Match 'Uninstall-ADTDeployment'
        $correction.ScriptSha256 | Should -BeNullOrEmpty
    }
}
