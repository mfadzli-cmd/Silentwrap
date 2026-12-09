BeforeDiscovery {
    $root = Join-Path $PSScriptRoot '..'
    $publicFunctions = Get-ChildItem -LiteralPath (Join-Path $root 'Silentwrap/Public') -Filter '*.ps1' |
        ForEach-Object { @{ Name = $_.BaseName } }
    # Filter on Extension: Windows PowerShell 5.1 ignores -Include when -LiteralPath is used.
    $sourceFiles = Get-ChildItem -LiteralPath $root -Recurse -File |
        Where-Object { $_.Extension -in @('.ps1', '.psm1', '.psd1') } |
        Where-Object { $_.FullName -notmatch '[\\/](\.git|out|output|tools|TestResults)[\\/]' } |
        ForEach-Object { @{ Name = $_.FullName.Substring((Resolve-Path $root).Path.Length + 1); Path = $_.FullName } }
}

BeforeAll {
    $manifestPath = Join-Path $PSScriptRoot '../Silentwrap/Silentwrap.psd1'
    Import-Module $manifestPath -Force
}

AfterAll {
    Remove-Module -Name Silentwrap -ErrorAction SilentlyContinue
}

Describe 'Module manifest' {
    It 'is valid' {
        { Test-ModuleManifest -Path $manifestPath -ErrorAction Stop } | Should -Not -Throw
    }

    It 'supports Windows PowerShell 5.1 and PowerShell 7' {
        $manifest = Import-PowerShellDataFile -LiteralPath $manifestPath
        $manifest.PowerShellVersion | Should -Be '5.1'
        $manifest.CompatiblePSEditions | Should -Be @('Desktop', 'Core')
    }

    It 'exports exactly the functions in the Public folder' {
        $expected = Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot '../Silentwrap/Public') -Filter '*.ps1' | ForEach-Object { $_.BaseName } | Sort-Object
        $exported = (Get-Module -Name Silentwrap).ExportedFunctions.Keys | Sort-Object

        $exported | Should -Be $expected
        (Import-PowerShellDataFile -LiteralPath $manifestPath).FunctionsToExport | Sort-Object | Should -Be $expected
    }
}

Describe 'Help for <Name>' -ForEach $publicFunctions {
    BeforeAll {
        $help = Get-Help -Name $Name -Full
    }

    It 'has a synopsis and a description' {
        $help.Synopsis | Should -Not -BeNullOrEmpty
        $help.Synopsis | Should -Not -Match "^\s*$Name"
        ($help.Description | Out-String).Trim() | Should -Not -BeNullOrEmpty
    }

    It 'has at least one example' {
        @($help.Examples.Example).Count | Should -BeGreaterThan 0
    }

    It 'describes every parameter' {
        $common = @([System.Management.Automation.Cmdlet]::CommonParameters) + @([System.Management.Automation.Cmdlet]::OptionalCommonParameters)
        $parameters = (Get-Command -Name $Name).Parameters.Keys | Where-Object { $_ -notin $common }
        foreach ($parameter in $parameters) {
            $text = ($help.Parameters.Parameter | Where-Object { $_.Name -eq $parameter }).Description | Out-String
            $text.Trim() | Should -Not -BeNullOrEmpty -Because "-$parameter needs a description"
        }
    }
}

Describe 'Source file <Name>' -ForEach $sourceFiles {
    It 'contains only ASCII, so Windows PowerShell 5.1 reads it correctly' {
        $bytes = [System.IO.File]::ReadAllBytes($Path)
        $nonAscii = @($bytes | Where-Object { $_ -gt 0x7E -or ($_ -lt 0x20 -and $_ -notin 0x09, 0x0A, 0x0D) })
        $nonAscii.Count | Should -Be 0
    }

    It 'parses without errors' {
        $tokens = $null
        $errors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
        $errors | Should -BeNullOrEmpty
    }
}
