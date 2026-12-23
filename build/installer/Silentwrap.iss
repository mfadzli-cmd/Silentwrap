; The Silentwrap installer, built by build/Build-Installer.ps1 with Inno Setup 6.
;
; It installs for the current user only, so it needs no administrator rights:
; the module goes to %LOCALAPPDATA%\Programs\Silentwrap and a shortcut to the
; Start menu. The shortcut runs Windows' own powershell.exe, so there is no
; other program to trust.

#ifndef AppVersion
  #error Build this with build/Build-Installer.ps1, which gives the version.
#endif

[Setup]
AppId={{6B1E3C0A-5D0F-4C27-9E0B-0C6C1E2B7A54}
AppName=Silentwrap
AppVersion={#AppVersion}
AppVerName=Silentwrap {#AppVersion}
AppPublisher=Muhamad Fadzli
AppPublisherURL=https://github.com/mfadzli-cmd/Silentwrap
AppSupportURL=https://github.com/mfadzli-cmd/Silentwrap/issues
VersionInfoVersion={#AppVersion}
PrivilegesRequired=lowest
DefaultDirName={autopf}\Silentwrap
DisableDirPage=yes
DisableProgramGroupPage=yes
MinVersion=10.0.18362
WizardStyle=modern
SetupIconFile=..\..\Silentwrap\Gui\Silentwrap.ico
UninstallDisplayIcon={app}\Silentwrap\Gui\Silentwrap.ico
OutputBaseFilename=SilentwrapSetup
Compression=lzma2
SolidCompression=yes

[Messages]
WelcomeLabel2=Silentwrap turns an app installer into an Intune package that has already been tested.%n%nIt installs for you only and needs no administrator rights.

[Tasks]
Name: desktopicon; Description: "Add a shortcut to the &desktop"; Flags: unchecked

[InstallDelete]
; An update replaces the whole module, so files a new version dropped are gone.
Type: filesandordirs; Name: "{app}\Silentwrap"

[Files]
Source: "..\..\Silentwrap\*"; DestDir: "{app}\Silentwrap"; Flags: recursesubdirs ignoreversion
Source: "..\..\LICENSE"; DestDir: "{app}"; DestName: "LICENSE.txt"; Flags: ignoreversion

[Icons]
Name: "{autoprograms}\Silentwrap"; Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File ""{app}\Silentwrap\Gui\Start-Window.ps1"""; WorkingDir: "{userdocs}"; IconFilename: "{app}\Silentwrap\Gui\Silentwrap.ico"; Comment: "Package apps for Intune, already tested"; AppUserModelID: "Silentwrap.Silentwrap"; Flags: runminimized
Name: "{autodesktop}\Silentwrap"; Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File ""{app}\Silentwrap\Gui\Start-Window.ps1"""; WorkingDir: "{userdocs}"; IconFilename: "{app}\Silentwrap\Gui\Silentwrap.ico"; Comment: "Package apps for Intune, already tested"; AppUserModelID: "Silentwrap.Silentwrap"; Flags: runminimized; Tasks: desktopicon

[Run]
Filename: "{autoprograms}\Silentwrap.lnk"; Description: "Open Silentwrap"; Flags: postinstall shellexec nowait skipifsilent

[Code]
// The settings, the saved AI key and the downloaded tools are not in the
// install folder. Ask before deleting them; a silent uninstall keeps them.
// Packages are in the folder the person chose and are never touched.
procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  DataFolder: String;
begin
  if CurUninstallStep <> usPostUninstall then
    exit;
  DataFolder := ExpandConstant('{localappdata}\Silentwrap');
  if UninstallSilent or not DirExists(DataFolder) then
    exit;
  if MsgBox('Also delete your Silentwrap settings, saved AI key and downloaded tools?' + #13#10#13#10 + 'Your packages are kept either way.', mbConfirmation, MB_YESNO or MB_DEFBUTTON2) = IDYES then
    DelTree(DataFolder, True, True, True);
end;
