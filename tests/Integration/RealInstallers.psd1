# Real installers used by the integration tests.
#
# These files are downloaded during the test run from the publisher (mostly
# GitHub releases) and checked against the SHA256 digest that GitHub, or the
# winget catalog, publishes for the file. They are never committed. EndToEnd marks the ones that the
# end-to-end tests install and uninstall on a CI runner. To update one, change the URL and
# take the new digest from the release page or:
#   gh api repos/<owner>/<repo>/releases/tags/<tag> --jq '.assets[] | .name + " " + .digest'
@{
    Installers = @(
        @{
            Name         = 'Notepad++ 8.9.9.1 installer'
            Url          = 'https://github.com/notepad-plus-plus/notepad-plus-plus/releases/download/v8.9.9.1/npp.8.9.9.1.Installer.x64.exe'
            Sha256       = 'CE3267F5C4E7E42F847E00F4B20234DA6150647203033CDDE34A69593EFC3152'
            ExpectedType = 'Nsis'
            # Its version text says '8.991'; the version numbers say 8.9.9.1.
            ExpectedVersion = '8.9.9.1'
            Markers      = @('NSIS header signature')
            EndToEnd     = $true
        }
        @{
            Name         = 'Notepad++ 8.9.9.1 MSI'
            Url          = 'https://github.com/notepad-plus-plus/notepad-plus-plus/releases/download/v8.9.9.1/npp.8.9.9.1.Installer.x64.msi'
            Sha256       = 'E3B0607A092CE2604FBDAC027DB2C94915995E8E568EBD226F8C5493C2F61A80'
            ExpectedType = 'Msi'
            Markers      = @('Compound file header')
            EndToEnd     = $true
        }
        @{
            Name         = 'WinMerge 2.16.60.2 installer'
            Url          = 'https://github.com/WinMerge/winmerge/releases/download/v2.16.60.2/WinMerge-2.16.60.2-x64-Setup.exe'
            Sha256       = '7B31E9FE35C8BE9537237BA30A6B67941855FF0A47721432CC7DDE1743F20B34'
            ExpectedType = 'InnoSetup'
            Markers      = @('Inno Setup data header')
            EndToEnd     = $true
        }
        @{
            # Has no version resource at all, so the name and version come from the file name.
            Name            = 'VLC 3.0.24 installer'
            Url             = 'https://download.videolan.org/pub/videolan/vlc/3.0.24/win64/vlc-3.0.24-win64.exe'
            Sha256          = 'D711E1E1FE52052748C39080C7DCE63F6B7E4C315EFEDF1774A3F1957B782FF3'
            ExpectedType    = 'Nsis'
            ExpectedVersion = '3.0.24'
            NoPublisher     = $true
            Markers         = @('NSIS header signature')
            EndToEnd        = $true
        }
        @{
            Name         = '7-Zip 26.06 MSI'
            Url          = 'https://github.com/ip7z/7zip/releases/download/26.06/7z2606-x64.msi'
            Sha256       = '6DC822569E777D9A3ECD5FFCBC22B55600AF87E6C5D9810A64E8566CF5A4AF9F'
            ExpectedType = 'Msi'
            Markers      = @('Compound file header')
            EndToEnd     = $false # GitHub's Windows runners already have 7-Zip installed.
        }
        @{
            # 7-Zip's own installer format, recognised by its version info.
            Name         = '7-Zip 26.06 installer'
            Url          = 'https://github.com/ip7z/7zip/releases/download/26.06/7z2606-x64.exe'
            Sha256       = '9B697F65ECC2D9B0152F5EE96D72DDE522A7827690349D9307935DACF40F42EC'
            ExpectedType = 'SevenZip'
            Markers      = @('7-Zip installer file name', '7-Zip installer description')
            EndToEnd     = $false # GitHub's Windows runners already have 7-Zip installed.
        }
        @{
            Name         = 'WiX 7.0.1 Additional Tools bundle'
            Url          = 'https://github.com/wixtoolset/wix/releases/download/v7.0.1/WixAdditionalTools.exe'
            Sha256       = 'E5572E8E83BE61708ED987BF80CA53FAE60BB26935461717ABCFCFC46035E158'
            ExpectedType = 'WixBurn'
            Markers      = @('.wixburn PE section')
            EndToEnd     = $true
        }
    )
}
