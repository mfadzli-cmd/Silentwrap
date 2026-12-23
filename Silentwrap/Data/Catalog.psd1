# The apps Silentwrap can download and package for you.
#
# Each entry names a package in the public winget catalog
# (https://github.com/microsoft/winget-pkgs). Silentwrap reads the newest
# version's manifest from there, downloads the installer from the vendor's own
# address in it, and checks the file against the manifest's SHA-256 before it
# uses it. Nothing is downloaded from anywhere else, and the installer is then
# identified and tested like any other.
#
# Fields:
#   Id          The winget package identifier (case as in winget-pkgs).
#   Name        The name shown in Silentwrap.
#   Publisher   The vendor.
#   Category    For grouping in the window.
#   Match       A regular expression for the app's name in Apps & features
#               (the uninstall registry key's DisplayName), so a scan of a PC
#               can tell that the app is installed.
#   Exclude     Optional. A regular expression for names Match would catch
#               that belong to another app (for example a beta channel).
#   Prefer      Optional. 'Msi' or 'Exe': which installer to use when the
#               manifest has both. The default prefers an MSI.
#
# To add an app: find its identifier with "winget search <name>", check the
# manifest has a machine-wide .msi or .exe installer, and add an entry. The
# catalog tests check every entry has the fields above.
@{
    SchemaVersion = 1
    Apps          = @(
        # Browsers
        @{ Id = 'Google.Chrome'; Name = 'Google Chrome'; Publisher = 'Google'; Category = 'Browsers'; Match = '^Google Chrome$' }
        @{ Id = 'Mozilla.Firefox'; Name = 'Mozilla Firefox'; Publisher = 'Mozilla'; Category = 'Browsers'; Match = '^Mozilla Firefox\b'; Exclude = '\b(ESR|Nightly|Developer Edition|Beta)\b'; Prefer = 'Exe' }
        @{ Id = 'Brave.Brave'; Name = 'Brave'; Publisher = 'Brave Software'; Category = 'Browsers'; Match = '^Brave$' }

        # Office, PDF and mail
        @{ Id = 'Adobe.Acrobat.Reader.64-bit'; Name = 'Adobe Acrobat Reader (64-bit)'; Publisher = 'Adobe'; Category = 'Office and PDF'; Match = '^Adobe Acrobat( Reader)?( DC)? ?\(64-bit\)$' }
        @{ Id = 'Foxit.FoxitReader'; Name = 'Foxit PDF Reader'; Publisher = 'Foxit Software'; Category = 'Office and PDF'; Match = '^Foxit (PDF )?Reader' }
        @{ Id = 'PDFsam.PDFsam'; Name = 'PDFsam Basic'; Publisher = 'Sober Lemur'; Category = 'Office and PDF'; Match = '^PDFsam Basic' }
        @{ Id = 'TheDocumentFoundation.LibreOffice'; Name = 'LibreOffice'; Publisher = 'The Document Foundation'; Category = 'Office and PDF'; Match = '^LibreOffice \d' }
        @{ Id = 'Mozilla.Thunderbird'; Name = 'Mozilla Thunderbird'; Publisher = 'Mozilla'; Category = 'Office and PDF'; Match = '^Mozilla Thunderbird\b'; Exclude = '\b(Beta|Daily)\b'; Prefer = 'Exe' }

        # Utilities
        @{ Id = '7zip.7zip'; Name = '7-Zip'; Publisher = 'Igor Pavlov'; Category = 'Utilities'; Match = '^7-Zip \d' }
        @{ Id = 'RARLab.WinRAR'; Name = 'WinRAR'; Publisher = 'RARLab'; Category = 'Utilities'; Match = '^WinRAR \d' }
        @{ Id = 'Notepad++.Notepad++'; Name = 'Notepad++'; Publisher = 'Notepad++ Team'; Category = 'Utilities'; Match = '^Notepad\+\+' }
        @{ Id = 'WinMerge.WinMerge'; Name = 'WinMerge'; Publisher = 'Thingamahoochie Software'; Category = 'Utilities'; Match = '^WinMerge\b' }
        @{ Id = 'voidtools.Everything'; Name = 'Everything'; Publisher = 'voidtools'; Category = 'Utilities'; Match = '^Everything \d' }
        @{ Id = 'Greenshot.Greenshot'; Name = 'Greenshot'; Publisher = 'Greenshot'; Category = 'Utilities'; Match = '^Greenshot\b' }
        @{ Id = 'ShareX.ShareX'; Name = 'ShareX'; Publisher = 'ShareX Team'; Category = 'Utilities'; Match = '^ShareX\b' }
        @{ Id = 'Microsoft.PowerToys'; Name = 'PowerToys'; Publisher = 'Microsoft'; Category = 'Utilities'; Match = '^PowerToys\b' }

        # Media and graphics
        @{ Id = 'VideoLAN.VLC'; Name = 'VLC media player'; Publisher = 'VideoLAN'; Category = 'Media and graphics'; Match = '^VLC media player' }
        @{ Id = 'Audacity.Audacity'; Name = 'Audacity'; Publisher = 'Audacity Team'; Category = 'Media and graphics'; Match = '^Audacity\b' }
        @{ Id = 'OBSProject.OBSStudio'; Name = 'OBS Studio'; Publisher = 'OBS Project'; Category = 'Media and graphics'; Match = '^OBS Studio\b' }
        @{ Id = 'HandBrake.HandBrake'; Name = 'HandBrake'; Publisher = 'The HandBrake Team'; Category = 'Media and graphics'; Match = '^HandBrake\b' }
        @{ Id = 'Inkscape.Inkscape'; Name = 'Inkscape'; Publisher = 'Inkscape'; Category = 'Media and graphics'; Match = '^Inkscape\b' }

        # Remote access and meetings
        @{ Id = 'Zoom.Zoom'; Name = 'Zoom Workplace'; Publisher = 'Zoom'; Category = 'Meetings and remote access'; Match = '^Zoom( Workplace)?( \((64|32)-bit\))?$' }
        @{ Id = 'TeamViewer.TeamViewer'; Name = 'TeamViewer'; Publisher = 'TeamViewer'; Category = 'Meetings and remote access'; Match = '^TeamViewer( \d+)?$' }
        @{ Id = 'Microsoft.RemoteDesktopClient'; Name = 'Remote Desktop'; Publisher = 'Microsoft'; Category = 'Meetings and remote access'; Match = '^Remote Desktop$' }
        @{ Id = 'Citrix.Workspace'; Name = 'Citrix Workspace'; Publisher = 'Citrix'; Category = 'Meetings and remote access'; Match = '^Citrix Workspace\b' }

        # Admin and developer tools
        @{ Id = 'Microsoft.VisualStudioCode'; Name = 'Visual Studio Code'; Publisher = 'Microsoft'; Category = 'Admin and developer tools'; Match = '^Microsoft Visual Studio Code\b'; Exclude = '\bInsiders\b' }
        @{ Id = 'Git.Git'; Name = 'Git'; Publisher = 'The Git Development Community'; Category = 'Admin and developer tools'; Match = '^Git( version [\d.]+)?$' }
        @{ Id = 'Microsoft.PowerShell'; Name = 'PowerShell 7'; Publisher = 'Microsoft'; Category = 'Admin and developer tools'; Match = '^PowerShell 7(-x64|-x86)?$' }
        @{ Id = 'PuTTY.PuTTY'; Name = 'PuTTY'; Publisher = 'Simon Tatham'; Category = 'Admin and developer tools'; Match = '^PuTTY release' }
        @{ Id = 'WinSCP.WinSCP'; Name = 'WinSCP'; Publisher = 'Martin Prikryl'; Category = 'Admin and developer tools'; Match = '^WinSCP\b' }
        @{ Id = 'WiresharkFoundation.Wireshark'; Name = 'Wireshark'; Publisher = 'Wireshark Foundation'; Category = 'Admin and developer tools'; Match = '^Wireshark\b' }
        @{ Id = 'Microsoft.AzureCLI'; Name = 'Azure CLI'; Publisher = 'Microsoft'; Category = 'Admin and developer tools'; Match = '^Microsoft Azure CLI\b' }
        @{ Id = 'OpenJS.NodeJS.LTS'; Name = 'Node.js LTS'; Publisher = 'OpenJS Foundation'; Category = 'Admin and developer tools'; Match = '^Node\.js$' }

        # Passwords and security
        @{ Id = 'KeePassXCTeam.KeePassXC'; Name = 'KeePassXC'; Publisher = 'KeePassXC Team'; Category = 'Passwords and security'; Match = '^KeePassXC$' }
        @{ Id = 'DominikReichl.KeePass'; Name = 'KeePass 2'; Publisher = 'Dominik Reichl'; Category = 'Passwords and security'; Match = '^KeePass Password Safe 2' }

        # Runtimes
        @{ Id = 'Microsoft.VCRedist.2015+.x64'; Name = 'Visual C++ Redistributable 2015-2022 (x64)'; Publisher = 'Microsoft'; Category = 'Runtimes'; Match = '^Microsoft Visual C\+\+ 2015-20\d\d Redistributable \(x64\)' }
        @{ Id = 'Microsoft.DotNet.DesktopRuntime.8'; Name = '.NET Desktop Runtime 8'; Publisher = 'Microsoft'; Category = 'Runtimes'; Match = '^Microsoft Windows Desktop Runtime - 8\.' }
        @{ Id = 'EclipseAdoptium.Temurin.21.JRE'; Name = 'Eclipse Temurin JRE 21'; Publisher = 'Eclipse Adoptium'; Category = 'Runtimes'; Match = '^Eclipse Temurin JRE .*\b21\.' }

        # Cloud storage
        @{ Id = 'Google.GoogleDrive'; Name = 'Google Drive'; Publisher = 'Google'; Category = 'Cloud storage'; Match = '^Google Drive$' }
        @{ Id = 'Dropbox.Dropbox'; Name = 'Dropbox'; Publisher = 'Dropbox'; Category = 'Cloud storage'; Match = '^Dropbox$' }
    )
}
