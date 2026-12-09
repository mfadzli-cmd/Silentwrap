BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../Silentwrap/Silentwrap.psd1') -Force
}

AfterAll {
    Remove-Module -Name Silentwrap -ErrorAction SilentlyContinue
}

Describe 'Test-SWPrerequisite' {
    BeforeEach {
        # A PC that has everything, with an empty Silentwrap cache.
        Mock -ModuleName Silentwrap Test-SWIsWindows { $true }
        Mock -ModuleName Silentwrap Get-SWWindowsEdition { [pscustomobject]@{ EditionId = 'Professional'; ProductName = 'Windows 11 Pro'; Build = 26100 } }
        Mock -ModuleName Silentwrap Get-SWVirtualizationState { 'Enabled' }
        Mock -ModuleName Silentwrap Test-SWSandboxInstalled { $true }
        Mock -ModuleName Silentwrap Get-SWSandboxProcess { @() }
        Mock -ModuleName Silentwrap Get-ExecutionPolicy { 'RemoteSigned' }
        Mock -ModuleName Silentwrap Test-SWUrlReachable { $true }

        $previousHome = $env:SILENTWRAP_HOME
        $env:SILENTWRAP_HOME = Join-Path ([System.IO.Path]::GetTempPath()) ('silentwrap-home-' + [guid]::NewGuid().ToString('N'))

        function Get-Check {
            param([object[]]$Results, [string]$Name)
            return $Results | Where-Object { $_.Check -eq $Name }
        }
    }

    AfterEach {
        Remove-Item -LiteralPath $env:SILENTWRAP_HOME -Recurse -Force -ErrorAction SilentlyContinue
        $env:SILENTWRAP_HOME = $previousHome
    }

    It 'passes every check on a PC that is ready' {
        $results = @(Test-SWPrerequisite)

        $results[0].PSObject.TypeNames | Should -Contain 'Silentwrap.Prerequisite'
        @($results | Where-Object { $_.Status -in 'Fail', 'Warning' }) | Should -BeNullOrEmpty
        (Get-Check $results 'Windows edition').Detail | Should -Match 'Windows 11 Pro'
        (Get-Check $results 'PSAppDeployToolkit').Status | Should -Be 'Info'
        (Get-Check $results 'Network: PowerShell Gallery').Status | Should -Be 'Pass'
        (Get-Check $results 'Network: GitHub').Status | Should -Be 'Pass'
    }

    It 'stops after the first check when this is not Windows' {
        Mock -ModuleName Silentwrap Test-SWIsWindows { $false }

        $results = @(Test-SWPrerequisite)

        (Get-Check $results 'Windows').Status | Should -Be 'Fail'
        Should -Invoke -ModuleName Silentwrap Get-SWWindowsEdition -Times 0 -Exactly
    }

    It 'fails Windows <EditionId> build <Build>' -ForEach @(
        @{ EditionId = 'Core'; Build = 26100; Reason = 'Home' }
        @{ EditionId = 'CoreSingleLanguage'; Build = 22631; Reason = 'Home' }
        @{ EditionId = 'Enterprise'; Build = 17763; Reason = '18305' }
    ) {
        Mock -ModuleName Silentwrap Get-SWWindowsEdition { [pscustomobject]@{ EditionId = $EditionId; ProductName = 'Windows'; Build = $Build } }

        $check = Get-Check @(Test-SWPrerequisite) 'Windows edition'

        $check.Status | Should -Be 'Fail'
        $check.Detail | Should -Match $Reason
    }

    It 'fails when virtualization is off, and explains how to turn it on' {
        Mock -ModuleName Silentwrap Get-SWVirtualizationState { 'Disabled' }

        $check = Get-Check @(Test-SWPrerequisite) 'Virtualization'

        $check.Status | Should -Be 'Fail'
        $check.Fix | Should -Match 'BIOS or UEFI'
    }

    It 'fails when Windows Sandbox is not turned on, and gives the command' {
        Mock -ModuleName Silentwrap Test-SWSandboxInstalled { $false }

        $results = @(Test-SWPrerequisite)

        (Get-Check $results 'Windows Sandbox').Status | Should -Be 'Fail'
        (Get-Check $results 'Windows Sandbox').Fix | Should -Match 'Containers-DisposableClientVM'
        Get-Check $results 'Running Sandbox' | Should -BeNullOrEmpty
    }

    It 'warns when a Sandbox is already open' {
        Mock -ModuleName Silentwrap Get-SWSandboxProcess { @([pscustomobject]@{ Name = 'WindowsSandbox'; Id = 1 }) }

        (Get-Check @(Test-SWPrerequisite) 'Running Sandbox').Status | Should -Be 'Warning'
    }

    It 'warns about a <Policy> execution policy' -ForEach @(
        @{ Policy = 'Restricted' }
        @{ Policy = 'AllSigned' }
    ) {
        Mock -ModuleName Silentwrap Get-ExecutionPolicy { $Policy }

        $check = Get-Check @(Test-SWPrerequisite) 'Execution policy'

        $check.Status | Should -Be 'Warning'
        $check.Fix | Should -Match 'RemoteSigned'
    }

    It 'warns when a download site cannot be reached' {
        Mock -ModuleName Silentwrap Test-SWUrlReachable { $Uri -notlike '*powershellgallery*' }

        $results = @(Test-SWPrerequisite)

        (Get-Check $results 'Network: PowerShell Gallery').Status | Should -Be 'Warning'
        (Get-Check $results 'Network: GitHub').Status | Should -Be 'Pass'
    }

    It 'skips the network with -SkipNetwork' {
        $results = @(Test-SWPrerequisite -SkipNetwork)

        @($results | Where-Object { $_.Check -like 'Network:*' }) | Should -BeNullOrEmpty
        Should -Invoke -ModuleName Silentwrap Test-SWUrlReachable -Times 0 -Exactly
    }

    It 'does not check the network when both tools are cached' {
        $psadt = Join-Path $env:SILENTWRAP_HOME 'Modules/PSAppDeployToolkit/4.1.8'
        $tool = Join-Path $env:SILENTWRAP_HOME 'Tools/IntuneWinAppUtil/1.8.7'
        New-Item -ItemType Directory -Path $psadt, $tool -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $psadt 'PSAppDeployToolkit.psd1') -Value '@{}'
        Set-Content -LiteralPath (Join-Path $tool 'IntuneWinAppUtil.exe') -Value 'x'

        $results = @(Test-SWPrerequisite)

        (Get-Check $results 'PSAppDeployToolkit').Status | Should -Be 'Pass'
        (Get-Check $results 'IntuneWinAppUtil').Status | Should -Be 'Pass'
        Should -Invoke -ModuleName Silentwrap Test-SWUrlReachable -Times 0 -Exactly
    }
}
