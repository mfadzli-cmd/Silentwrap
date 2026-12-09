# Silentwrap installer rules.
#
# Each installer type lists the markers that identify it and the silent switches
# that its vendor documents. Every switch here must come from the page in
# Documentation. Detection results always say which markers were found, so a
# rule can be checked against a real file.
#
# Marker kinds:
#   FileHeader  Hex bytes at the very start of the file.
#   PeSection   A section name in the PE (Windows executable) header.
#   Bytes       Bytes anywhere in the scanned part of the file. Give either
#               Hex, or Text with Encoding Ascii or Utf16 (UTF-16LE, used in
#               version info and other resources).
#
# UninstallWaitsForChildProcesses (optional): the uninstaller starts another
# process and exits before the uninstall is done, so PSADT must wait for it.
#
# Confidence is High, Medium or Low. When markers of several types are found,
# the type with the highest confidence wins. On a tie, the type listed first
# wins, which is why bundle formats come before the formats they can contain.
@{
    SchemaVersion  = 1

    InstallerTypes = @(
        @{
            Id                 = 'Msi'
            DisplayName        = 'Windows Installer (MSI)'
            FileKind           = 'Msi'
            Markers            = @(
                @{ Name = 'Compound file header'; Kind = 'FileHeader'; Hex = 'D0CF11E0A1B11AE1'; Confidence = 'Medium' }
            )
            InstallArguments   = '/qn /norestart'
            UninstallArguments = '/qn /norestart'
            Documentation      = 'https://learn.microsoft.com/windows/win32/msi/standard-installer-command-line-options'
            Notes              = @(
                'The generated package runs msiexec through PSADT, which also writes an MSI log.'
                'Uninstall uses the ProductCode, so it does not need the original .msi file.'
            )
        }
        @{
            Id                 = 'WixBurn'
            DisplayName        = 'WiX Burn bundle'
            FileKind           = 'Exe'
            Markers            = @(
                @{ Name = '.wixburn PE section'; Kind = 'PeSection'; Value = '.wixburn'; Confidence = 'High' }
            )
            InstallArguments   = '/quiet /norestart'
            UninstallArguments = '/uninstall /quiet /norestart'
            Documentation      = 'https://docs.firegiant.com/wix/tools/burn/'
            Notes              = @(
                'These are the switches of the standard bootstrapper application. A bundle with a custom bootstrapper application can use different ones, which the Sandbox test will show.'
                'Uninstall runs the cached bundle named in the uninstall registry key.'
            )
        }
        @{
            Id                 = 'Nsis'
            DisplayName        = 'Nullsoft Scriptable Install System (NSIS)'
            FileKind           = 'Exe'
            Markers            = @(
                @{ Name = 'NSIS header signature'; Kind = 'Bytes'; Hex = 'EFBEADDE4E756C6C736F6674496E7374'; Confidence = 'High' }
                @{ Name = 'NSIS manifest name'; Kind = 'Bytes'; Text = 'Nullsoft.NSIS.exehead'; Encoding = 'Ascii'; Confidence = 'Medium' }
            )
            InstallArguments   = '/S'
            UninstallArguments = '/S'
            # The NSIS uninstaller copies itself to a temp folder, starts that copy
            # and exits at once. PSADT must wait for the copy to finish.
            UninstallWaitsForChildProcesses = $true
            Documentation      = 'https://nsis.sourceforge.io/Docs/Chapter3.html'
            Notes              = @(
                'The /S switch is case-sensitive.'
                'The uninstaller is a separate file. Its path is read from the uninstall registry key after install.'
                'The uninstaller hands over to a copy of itself and exits at once, so PSADT waits for its child processes (-WaitForChildProcesses).'
            )
        }
        @{
            Id                 = 'InnoSetup'
            DisplayName        = 'Inno Setup'
            FileKind           = 'Exe'
            Markers            = @(
                @{ Name = 'Inno Setup data header'; Kind = 'Bytes'; Text = 'Inno Setup Setup Data ('; Encoding = 'Ascii'; Confidence = 'High' }
                @{ Name = 'Inno Setup loader table'; Kind = 'Bytes'; Hex = '72446C507453CDE6D77B0B2A'; Confidence = 'High' }
                @{ Name = 'Inno Setup version info'; Kind = 'Bytes'; Text = 'built with Inno Setup'; Encoding = 'Utf16'; Confidence = 'Medium' }
            )
            InstallArguments   = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP-'
            UninstallArguments = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART'
            Documentation      = 'https://jrsoftware.org/ishelp/topic_setupcmdline.htm'
            Notes              = @(
                'Uninstaller switches: https://jrsoftware.org/ishelp/topic_uninstcmdline.htm'
                'The uninstaller (usually unins000.exe) is read from the uninstall registry key after install.'
            )
        }
        @{
            Id                 = 'SevenZip'
            DisplayName        = '7-Zip installer'
            FileKind           = 'Exe'
            Markers            = @(
                # Version info of 7-Zip's own installer (C/Util/7zipInstall/resource.rc).
                @{ Name = '7-Zip installer file name'; Kind = 'Bytes'; Text = '7zipInstall.exe'; Encoding = 'Utf16'; Confidence = 'High' }
                @{ Name = '7-Zip installer description'; Kind = 'Bytes'; Text = '7-Zip Installer'; Encoding = 'Utf16'; Confidence = 'Medium' }
            )
            InstallArguments   = '/S'
            UninstallArguments = '/S'
            # Uninstall.exe copies itself to a temp folder, starts that copy and exits.
            UninstallWaitsForChildProcesses = $true
            Documentation      = 'https://www.7-zip.org/faq.html'
            Notes              = @(
                'This is the installer of 7-Zip itself, not a 7-Zip self-extracting archive. The /S switch is case-sensitive.'
                'Uninstall.exe also takes /S: the installer writes it to QuietUninstallString, and 7-Zip''s source (C/Util/7zipUninstall) handles it.'
                'The uninstaller hands over to a copy of itself in a temp folder and exits at once, so PSADT waits for its child processes (-WaitForChildProcesses).'
                'The app registers as "7-Zip <version> (x64)", so the Sandbox test corrects the uninstall name.'
            )
        }
        @{
            Id                 = 'InstallShield'
            DisplayName        = 'InstallShield'
            FileKind           = 'Exe'
            Markers            = @(
                @{ Name = 'InstallShield in version info'; Kind = 'Bytes'; Text = 'InstallShield'; Encoding = 'Utf16'; Confidence = 'Medium' }
                @{ Name = 'InstallShield text'; Kind = 'Bytes'; Text = 'InstallShield'; Encoding = 'Ascii'; Confidence = 'Low' }
            )
            InstallArguments   = '/s /v"/qn REBOOT=ReallySuppress"'
            UninstallArguments = $null
            Documentation      = 'https://docs.revenera.com/installshield/helplibrary/IHelpSetup_EXECmdLine.htm'
            Notes              = @(
                'These switches are for Basic MSI projects. InstallScript projects need a recorded response file (setup.exe /r, then /s /f1"setup.iss"); the Sandbox test shows which kind this is.'
                'The uninstall command is read from the uninstall registry key after install.'
            )
        }
    )
}
