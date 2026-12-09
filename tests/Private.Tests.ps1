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

Describe 'Find-SWFileMarker' {
    BeforeAll {
        # 'NEEDLE' starts at offset 13, so with a 16-byte buffer it crosses the first chunk boundary.
        $path = Join-Path $fixtures 'search.bin'
        [System.IO.File]::WriteAllBytes($path, [System.Text.Encoding]::ASCII.GetBytes('0123456789abcNEEDLExyzNEEDLE-end'))
    }

    It 'finds a pattern that crosses a chunk boundary' {
        $found = InModuleScope Silentwrap -Parameters @{ Path = $path } {
            Find-SWFileMarker -Path $Path -Pattern @{ n = [System.Text.Encoding]::ASCII.GetBytes('NEEDLE') } -BufferSize 16
        }

        $found['n'] | Should -Be 13
    }

    It 'finds the first occurrence after Offset' {
        $found = InModuleScope Silentwrap -Parameters @{ Path = $path } {
            Find-SWFileMarker -Path $Path -Pattern @{ n = [System.Text.Encoding]::ASCII.GetBytes('NEEDLE') } -Offset 14 -BufferSize 16
        }

        $found['n'] | Should -Be 22
    }

    It 'does not search past Length' {
        $found = InModuleScope Silentwrap -Parameters @{ Path = $path } {
            Find-SWFileMarker -Path $Path -Pattern @{ n = [System.Text.Encoding]::ASCII.GetBytes('NEEDLE') } -Length 18
        }

        $found.ContainsKey('n') | Should -BeFalse
    }

    It 'returns only the patterns that were found' {
        $found = InModuleScope Silentwrap -Parameters @{ Path = $path } {
            Find-SWFileMarker -Path $Path -Pattern @{
                yes = [System.Text.Encoding]::ASCII.GetBytes('-end')
                no  = [System.Text.Encoding]::ASCII.GetBytes('missing')
            }
        }

        $found.Keys | Should -Be @('yes')
        $found['yes'] | Should -Be 28
    }

    It 'matches bytes exactly, including bytes above 0x7F' {
        $binary = Join-Path $fixtures 'binary.bin'
        [System.IO.File]::WriteAllBytes($binary, [byte[]](0x00, 0xEF, 0xBE, 0xAD, 0xDE, 0xFF))

        $found = InModuleScope Silentwrap -Parameters @{ Path = $binary } {
            Find-SWFileMarker -Path $Path -Pattern @{ sig = [byte[]](0xEF, 0xBE, 0xAD, 0xDE) }
        }

        $found['sig'] | Should -Be 1
    }
}

Describe 'Get-SWPeInfo' {
    It 'returns nothing for a file that is not a PE file' {
        $file = New-SWTestInstaller -Kind Text -Directory $fixtures

        $info = InModuleScope Silentwrap -Parameters @{ Path = $file.FullName } { Get-SWPeInfo -Path $Path }

        $info | Should -BeNullOrEmpty
    }

    It 'returns nothing for a truncated PE file' {
        $path = Join-Path $fixtures 'truncated.exe'
        $bytes = [System.IO.File]::ReadAllBytes((New-SWTestInstaller -Kind PlainExe -Directory $fixtures).FullName)
        [System.IO.File]::WriteAllBytes($path, $bytes[0..200])

        $info = InModuleScope Silentwrap -Parameters @{ Path = $path } { Get-SWPeInfo -Path $Path }

        $info | Should -BeNullOrEmpty
    }

    It 'reads the machine, format and sections' {
        $path = Join-Path $fixtures 'pe64.exe'
        New-SWTestPeFile -Path $path -Machine 0x8664 -Pe32Plus -Section @(
            @{ Name = '.text'; Data = (New-Object byte[] 10) }
            @{ Name = '.wixburn'; Data = (New-Object byte[] 10) }
        ) | Out-Null

        $info = InModuleScope Silentwrap -Parameters @{ Path = $path } { Get-SWPeInfo -Path $Path }

        $info.Architecture | Should -Be 'x64'
        $info.Is64BitImage | Should -BeTrue
        $info.Sections.Name | Should -Be @('.text', '.wixburn')
        $info.OverlayOffset | Should -Be -1
    }

    It 'finds the overlay and leaves the signature out of it' {
        $path = Join-Path $fixtures 'overlay.exe'
        New-SWTestPeFile -Path $path -Section @(@{ Name = '.text'; Data = (New-Object byte[] 10) }) -Overlay (New-Object byte[] 300) -CertificateSize 128 | Out-Null

        $info = InModuleScope Silentwrap -Parameters @{ Path = $path } { Get-SWPeInfo -Path $Path }

        $info.Architecture | Should -Be 'x86'
        $info.Is64BitImage | Should -BeFalse
        $info.OverlayOffset | Should -Be 0x600
        $info.OverlayLength | Should -Be 300
        $info.CertificateOffset | Should -Be (0x600 + 300)
        $info.CertificateSize | Should -Be 128
    }

    It 'reports no overlay when only a signature follows the sections' {
        $path = Join-Path $fixtures 'signed-only.exe'
        New-SWTestPeFile -Path $path -Section @(@{ Name = '.text'; Data = (New-Object byte[] 10) }) -CertificateSize 128 | Out-Null

        $info = InModuleScope Silentwrap -Parameters @{ Path = $path } { Get-SWPeInfo -Path $Path }

        $info.OverlayOffset | Should -Be -1
        $info.OverlayLength | Should -Be 0
    }
}

Describe 'ConvertTo-SWMarkerByte' {
    It 'converts <Name>' -ForEach @(
        @{ Name = 'hex'; Marker = @{ Name = 'h'; Hex = 'EFBEad00' }; Expected = [byte[]](0xEF, 0xBE, 0xAD, 0x00) }
        @{ Name = 'ASCII text'; Marker = @{ Name = 'a'; Text = 'AB'; Encoding = 'Ascii' }; Expected = [byte[]](0x41, 0x42) }
        @{ Name = 'text with no encoding as ASCII'; Marker = @{ Name = 'd'; Text = 'AB' }; Expected = [byte[]](0x41, 0x42) }
        @{ Name = 'UTF-16 text'; Marker = @{ Name = 'u'; Text = 'AB'; Encoding = 'Utf16' }; Expected = [byte[]](0x41, 0x00, 0x42, 0x00) }
    ) {
        $bytes = InModuleScope Silentwrap -Parameters @{ Marker = $Marker } { ConvertTo-SWMarkerByte -Marker $Marker }

        $bytes | Should -Be $Expected
    }

    It 'rejects <Name>' -ForEach @(
        @{ Name = 'odd-length hex'; Marker = @{ Name = 'bad'; Hex = 'ABC' } }
        @{ Name = 'non-hex characters'; Marker = @{ Name = 'bad'; Hex = 'ZZ' } }
        @{ Name = 'an unknown encoding'; Marker = @{ Name = 'bad'; Text = 'x'; Encoding = 'Utf32' } }
        @{ Name = 'a marker with no value'; Marker = @{ Name = 'bad' } }
    ) {
        { InModuleScope Silentwrap -Parameters @{ Marker = $Marker } { ConvertTo-SWMarkerByte -Marker $Marker } } | Should -Throw
    }
}
