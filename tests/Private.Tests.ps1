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

Describe 'ConvertTo-SWPSLiteral' {
    It 'turns <Name> into one string constant with the same text' -ForEach @(
        @{ Name = 'plain text'; Value = 'Contoso App'; Expected = 'Contoso App' }
        @{ Name = 'an apostrophe'; Value = "O'Reilly"; Expected = "O'Reilly" }
        @{ Name = 'typographic quotes'; Value = ('a' + [char]0x2018 + 'b' + [char]0x2019 + 'c' + [char]0x201A + 'd' + [char]0x201B); Expected = ('a' + [char]0x2018 + 'b' + [char]0x2019 + 'c' + [char]0x201A + 'd' + [char]0x201B) }
        @{ Name = 'a subexpression'; Value = '$(Remove-Item C:\) and $env:PATH'; Expected = '$(Remove-Item C:\) and $env:PATH' }
        @{ Name = 'new lines and control characters'; Value = "a`r`nb`tc`0d"; Expected = 'abcd' }
        @{ Name = 'a line separator'; Value = ('a' + [char]0x2028 + 'b'); Expected = 'ab' }
        @{ Name = 'an empty string'; Value = ''; Expected = '' }
    ) {
        $literal = InModuleScope Silentwrap -Parameters @{ Value = $Value } { ConvertTo-SWPSLiteral -Value $Value }

        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseInput('$x = ' + $literal, [ref]$null, [ref]$errors)
        $errors | Should -BeNullOrEmpty
        $value = $ast.EndBlock.Statements[0].Right.Expression
        $value | Should -BeOfType ([System.Management.Automation.Language.StringConstantExpressionAst])
        $value.Value | Should -BeExactly $Expected
    }

    It 'turns $null into an empty string' {
        InModuleScope Silentwrap { ConvertTo-SWPSLiteral -Value $null } | Should -BeExactly "''"
    }
}

Describe 'ConvertTo-SWPsadtScript' {
    BeforeAll {
        $templatePath = New-SWTestPsadtTemplate -Destination $fixtures -Name 'template'
        $template = [System.IO.File]::ReadAllText((Join-Path $templatePath 'Invoke-AppDeployToolkit.ps1'))
        $blocks = @{ Install = @('Start-ADTProcess -FilePath a.exe'); Uninstall = @('Uninstall-ADTApplication -Name a'); Repair = @('Start-ADTProcess -FilePath a.exe') }
    }

    It 'stops when a task comment is missing' {
        $broken = New-SWTestPsadtTemplate -Destination $fixtures -Name 'no-repair' -WithoutRepairAnchor
        $text = [System.IO.File]::ReadAllText((Join-Path $broken 'Invoke-AppDeployToolkit.ps1'))

        { InModuleScope Silentwrap -Parameters @{ Text = $text; Blocks = $blocks } { ConvertTo-SWPsadtScript -TemplateText $Text -SessionValue @{} -TaskBlock $Blocks } } |
            Should -Throw "*'## <Perform Repair tasks here>' comment in Repair-ADTDeployment*"
    }

    It 'stops when an $adtSession key is missing' {
        { InModuleScope Silentwrap -Parameters @{ Text = $template; Blocks = $blocks } { ConvertTo-SWPsadtScript -TemplateText $Text -SessionValue @{ NoSuchKey = "'x'" } -TaskBlock $Blocks } } |
            Should -Throw "*no 'NoSuchKey'*"
    }

    It 'stops when the template has no $adtSession hashtable' {
        $text = $template.Replace('$adtSession = @{', '$otherSession = @{')

        { InModuleScope Silentwrap -Parameters @{ Text = $text; Blocks = $blocks } { ConvertTo-SWPsadtScript -TemplateText $Text -SessionValue @{} -TaskBlock $Blocks } } |
            Should -Throw '*no $adtSession*'
    }

    It 'stops when the template does not parse' {
        { InModuleScope Silentwrap -Parameters @{ Blocks = $blocks } { ConvertTo-SWPsadtScript -TemplateText 'function {' -SessionValue @{} -TaskBlock $Blocks } } |
            Should -Throw '*does not parse*'
    }

    It 'keeps the template text that it does not change' {
        $result = InModuleScope Silentwrap -Parameters @{ Text = $template; Blocks = $blocks } { ConvertTo-SWPsadtScript -TemplateText $Text -SessionValue @{} -TaskBlock $Blocks }

        $result | Should -Match ([regex]::Escape('## <Perform Pre-Installation tasks here>'))
        $result | Should -Match ([regex]::Escape('DeployAppScriptFriendlyName = $MyInvocation.MyCommand.Name'))
    }
}

Describe 'Get-SWDeploymentBlock' {
    It 'refuses an EXE installer with no install arguments' {
        { InModuleScope Silentwrap { Get-SWDeploymentBlock -InstallerType Nsis -FileName 'a.exe' -InstallArguments '' -UninstallDisplayName 'A' } } | Should -Throw '*No silent install arguments*'
    }

    It 'refuses an EXE installer with no uninstall name' {
        { InModuleScope Silentwrap { Get-SWDeploymentBlock -InstallerType Nsis -FileName 'a.exe' -InstallArguments '/S' -UninstallDisplayName '' } } | Should -Throw '*UninstallDisplayName*'
    }
}

Describe 'Get-SWPsadtModule' {
    BeforeEach {
        $previousHome = $env:SILENTWRAP_HOME
        $env:SILENTWRAP_HOME = Join-Path $fixtures ('cache-' + [guid]::NewGuid().ToString('N'))
        $manifestFolder = Join-Path $env:SILENTWRAP_HOME 'Modules/PSAppDeployToolkit/4.1.8'
    }

    AfterEach {
        $env:SILENTWRAP_HOME = $previousHome
    }

    It 'uses the cached module without downloading it again' {
        New-Item -ItemType Directory -Path $manifestFolder -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $manifestFolder 'PSAppDeployToolkit.psd1') -Value "@{ ModuleVersion = '4.1.8'; GUID = '8c3c366b-8606-4576-9f2d-4051144f7ca2' }"
        Mock -ModuleName Silentwrap Save-Module { }

        $path = InModuleScope Silentwrap { Get-SWPsadtModule }

        $path | Should -Be (Join-Path $manifestFolder 'PSAppDeployToolkit.psd1')
        Should -Invoke -ModuleName Silentwrap Save-Module -Times 0 -Exactly
    }

    It 'saves the pinned version from the PowerShell Gallery when it is missing' {
        Mock -ModuleName Silentwrap Save-Module {
            $folder = Join-Path $Path "$Name/$RequiredVersion"
            New-Item -ItemType Directory -Path $folder -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $folder 'PSAppDeployToolkit.psd1') -Value "@{ ModuleVersion = '4.1.8'; GUID = '8c3c366b-8606-4576-9f2d-4051144f7ca2' }"
        }

        InModuleScope Silentwrap { Get-SWPsadtModule } | Out-Null

        Should -Invoke -ModuleName Silentwrap Save-Module -Times 1 -Exactly -ParameterFilter {
            $Name -eq 'PSAppDeployToolkit' -and $RequiredVersion -eq '4.1.8' -and $Repository -eq 'PSGallery'
        }
    }

    It 'refuses a cached module with the wrong GUID' {
        New-Item -ItemType Directory -Path $manifestFolder -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $manifestFolder 'PSAppDeployToolkit.psd1') -Value "@{ ModuleVersion = '4.1.8'; GUID = '00000000-0000-0000-0000-000000000000' }"

        { InModuleScope Silentwrap { Get-SWPsadtModule } } | Should -Throw '*needs version 4.1.8 with GUID*'
    }
}

Describe 'Resolve-SWProductVersion' {
    It 'uses the version numbers when the text is a different plain version' {
        $result = InModuleScope Silentwrap {
            Resolve-SWProductVersion -VersionInfo ([pscustomobject]@{ ProductVersion = '8.991'; ProductVersionNumber = '8.9.9.1'; FileVersion = '8.9.9.1' })
        }

        $result.Version | Should -BeExactly '8.9.9.1'
        $result.Note | Should -Match "text is '8\.991'.*numbers are 8\.9\.9\.1"
    }

    It 'keeps the text when it agrees with the numbers' -ForEach @(
        @{ Text = '2.16.60.2'; Number = '2.16.60.2' }
        @{ Text = '8.9'; Number = '8.9.0.0' }
        @{ Text = '1.2.3'; Number = '1.2.3.0' }
    ) {
        $result = InModuleScope Silentwrap -Parameters @{ Text = $Text; Number = $Number } {
            Resolve-SWProductVersion -VersionInfo ([pscustomobject]@{ ProductVersion = $Text; ProductVersionNumber = $Number; FileVersion = $null })
        }

        $result.Version | Should -BeExactly $Text
        $result.Note | Should -BeNullOrEmpty
    }

    It 'keeps text that is not a plain version' {
        $result = InModuleScope Silentwrap {
            Resolve-SWProductVersion -VersionInfo ([pscustomobject]@{ ProductVersion = '4.1.8+af17af7'; ProductVersionNumber = '4.1.8.0'; FileVersion = $null })
        }

        $result.Version | Should -BeExactly '4.1.8+af17af7'
        $result.Note | Should -BeNullOrEmpty
    }

    It 'keeps the text when there are no version numbers' {
        $result = InModuleScope Silentwrap {
            Resolve-SWProductVersion -VersionInfo ([pscustomobject]@{ ProductVersion = '8.991'; ProductVersionNumber = $null; FileVersion = $null })
        }

        $result.Version | Should -BeExactly '8.991'
    }

    It 'falls back to the file version without product version text' {
        $result = InModuleScope Silentwrap {
            Resolve-SWProductVersion -VersionInfo ([pscustomobject]@{ ProductVersion = $null; ProductVersionNumber = $null; FileVersion = '3.0.1' })
        }

        $result.Version | Should -BeExactly '3.0.1'
    }

    It 'returns no version without version information' {
        $result = InModuleScope Silentwrap { Resolve-SWProductVersion -VersionInfo $null }

        $result.Version | Should -BeNullOrEmpty
        $result.Note | Should -BeNullOrEmpty
    }
}

Describe 'Get-SWFileNameVersion' {
    It 'reads <Version> and <Name> from <FileName>' -ForEach @(
        @{ FileName = 'vlc-3.0.24-win64.exe'; Name = 'vlc'; Version = '3.0.24' }
        @{ FileName = 'C:\Downloads\npp.8.6.9.Installer.x64.exe'; Name = 'npp'; Version = '8.6.9' }
        @{ FileName = 'Firefox Setup 133.0.3.exe'; Name = 'Firefox Setup'; Version = '133.0.3' }
        @{ FileName = 'putty-64bit-0.81-installer.msi'; Name = 'putty-64bit'; Version = '0.81' }
        @{ FileName = 'tool_v2.4.exe'; Name = 'tool'; Version = '2.4' }
        @{ FileName = 'app-1.2.3.4.5.exe'; Name = 'app'; Version = $null }
    ) {
        $result = InModuleScope Silentwrap -Parameters @{ FileName = $FileName } {
            Get-SWFileNameVersion -FileName $FileName
        }

        if ($null -eq $Version) {
            $result | Should -BeNullOrEmpty
        }
        else {
            $result.Version | Should -BeExactly $Version
            $result.Name | Should -BeExactly $Name
        }
    }

    It 'finds no version in <FileName>' -ForEach @(
        @{ FileName = '7z2409-x64.exe' }
        @{ FileName = 'setup.exe' }
        @{ FileName = 'vendor-win64.exe' }
    ) {
        $result = InModuleScope Silentwrap -Parameters @{ FileName = $FileName } {
            Get-SWFileNameVersion -FileName $FileName
        }

        $result | Should -BeNullOrEmpty
    }

    It 'gives no name when the version comes first' {
        $result = InModuleScope Silentwrap { Get-SWFileNameVersion -FileName '2.0.1-setup.exe' }

        $result.Version | Should -BeExactly '2.0.1'
        $result.Name | Should -BeNullOrEmpty
    }
}
