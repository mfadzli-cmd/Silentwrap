BeforeDiscovery {
    $onWindows = [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT
}

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../Silentwrap/Silentwrap.psd1') -Force
    $previousHome = $env:SILENTWRAP_HOME
    $env:SILENTWRAP_HOME = Join-Path ([System.IO.Path]::GetTempPath()) ('silentwrap-home-' + [guid]::NewGuid().ToString('N'))
}

AfterAll {
    Remove-Item -LiteralPath $env:SILENTWRAP_HOME -Recurse -Force -ErrorAction SilentlyContinue
    $env:SILENTWRAP_HOME = $previousHome
    Remove-Module -Name Silentwrap -ErrorAction SilentlyContinue
}

Describe 'The real IntuneWinAppUtil.exe' -Tag 'Integration', 'Windows' -Skip:(-not $onWindows) {
    BeforeAll {
        $tool = InModuleScope Silentwrap { Get-SWIntuneWinAppUtil }
    }

    It 'is downloaded from Microsoft at the pinned commit and matches the pinned SHA256' {
        Test-Path -LiteralPath $tool | Should -BeTrue
        (Get-FileHash -LiteralPath $tool -Algorithm SHA256).Hash | Should -Be 'C1BA45B5CB939E84AF064BB7FF4B38FB3DFE33C8DC1078FD9B157672EAE671F6'
    }

    It 'has a valid Authenticode signature from Microsoft Corporation' {
        $signature = Get-AuthenticodeSignature -FilePath $tool
        $signature.Status | Should -Be 'Valid'
        $signature.SignerCertificate.Subject | Should -Match '(^|,\s*)O=Microsoft Corporation(,|$)'
        InModuleScope Silentwrap -Parameters @{ Tool = $tool } { Test-SWMicrosoftSignature -Path $Tool -Signer 'Microsoft Corporation' } | Should -BeNullOrEmpty
    }

    It 'refuses a copy with one byte changed' {
        $copy = Join-Path ([System.IO.Path]::GetTempPath()) ('IntuneWinAppUtil-changed-' + [guid]::NewGuid().ToString('N') + '.exe')
        $bytes = [System.IO.File]::ReadAllBytes($tool)
        $bytes[1000] = $bytes[1000] -bxor 0xFF
        [System.IO.File]::WriteAllBytes($copy, $bytes)
        try {
            InModuleScope Silentwrap -Parameters @{ Copy = $copy } { Test-SWIntuneWinAppUtilFile -Path $Copy } | Should -Match 'its SHA256 is'
            InModuleScope Silentwrap -Parameters @{ Copy = $copy } { Test-SWMicrosoftSignature -Path $Copy -Signer 'Microsoft Corporation' } | Should -Match 'not valid'
        }
        finally {
            Remove-Item -LiteralPath $copy -Force
        }
    }

    It 'replaces a cached copy that was changed' {
        $bytes = [System.IO.File]::ReadAllBytes($tool)
        $bytes[1000] = $bytes[1000] -bxor 0xFF
        [System.IO.File]::WriteAllBytes($tool, $bytes)

        $again = InModuleScope Silentwrap { Get-SWIntuneWinAppUtil } 3>$null

        $again | Should -Be $tool
        (Get-FileHash -LiteralPath $tool -Algorithm SHA256).Hash | Should -Be 'C1BA45B5CB939E84AF064BB7FF4B38FB3DFE33C8DC1078FD9B157672EAE671F6'
    }
}
