; The Silentwrap installer, built by build/Build-RustInstaller.ps1 with Inno Setup 6.
;
; It installs for the current user only, so it needs no administrator rights.

#ifndef AppVersion
  #error Build this with build/Build-RustInstaller.ps1, which gives the version.
#endif

[Setup]
AppId={{6B1E3C0A-5D0F-4C27-9E0B-0C6C1E2B7A54}
AppName=Silentwrap
AppVersion={#AppVersion}
AppVerName=Silentwrap {#AppVersion}
AppPublisher=Muhamad Fadzli
AppPublisherURL=https://github.com/mfadzli-cmd/Silentwrap
AppSupportURL=https://github.com/mfadzli-cmd/Silentwrap/issues
VersionInfoVersion={#NumericVersion}
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.17763
DefaultDirName={autopf}\Silentwrap
; A window that has just opened doesn't always answer when Windows asks it to
; close, and then its file can't be replaced.
CloseApplications=force
DisableDirPage=yes
DisableProgramGroupPage=yes
WizardStyle=modern
SetupIconFile=icons\icon.ico
UninstallDisplayIcon={app}\silentwrap-app.exe
OutputBaseFilename=SilentwrapSetup
Compression=lzma2
SolidCompression=yes

[Messages]
WelcomeLabel2=Silentwrap patches the apps Windows Update doesn't, with Intune, SCCM or any other tool.%n%nIt installs for you only and needs no administrator rights.

[Tasks]
Name: desktopicon; Description: "Add a shortcut to the &desktop"; Flags: unchecked

[Files]
Source: "{#Programs}\silentwrap-app.exe"; DestDir: "{app}"; Flags: ignoreversion
; The same things from the command line.
Source: "{#Programs}\silentwrap.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\..\LICENSE"; DestDir: "{app}"; DestName: "LICENSE.txt"; Flags: ignoreversion

[Icons]
Name: "{autoprograms}\Silentwrap"; Filename: "{app}\silentwrap-app.exe"
Name: "{autodesktop}\Silentwrap"; Filename: "{app}\silentwrap-app.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\silentwrap-app.exe"; Description: "Open Silentwrap"; Flags: postinstall nowait skipifsilent

[UninstallDelete]
; Downloaded installers, the app list and the window's own files. Packages are
; in the folder the person chose and stay.
Type: filesandordirs; Name: "{localappdata}\Silentwrap\Downloads"
Type: files; Name: "{localappdata}\Silentwrap\catalog.txt"
Type: dirifempty; Name: "{localappdata}\Silentwrap"
Type: filesandordirs; Name: "{localappdata}\io.github.mfadzli-cmd.silentwrap"

[Code]
const
  WebView2 = 'Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}';

function HasWebView2: Boolean;
var
  Version: String;
begin
  Result :=
    (RegQueryStringValue(HKLM32, 'SOFTWARE\' + WebView2, 'pv', Version)
      or RegQueryStringValue(HKCU, 'Software\' + WebView2, 'pv', Version))
    and (Version <> '') and (Version <> '0.0.0.0');
end;

// Windows 11 has it, and so do most Windows 10 PCs.
procedure CurStepChanged(CurStep: TSetupStep);
var
  Code: Integer;
begin
  if (CurStep <> ssPostInstall) or WizardSilent or HasWebView2 then
    exit;
  if MsgBox('Silentwrap''s window needs Microsoft Edge WebView2, which this PC doesn''t have.' + #13#10#13#10 + 'Open Microsoft''s download page?', mbConfirmation, MB_YESNO) = IDYES then
    ShellExec('open', 'https://developer.microsoft.com/microsoft-edge/webview2/#download', '', '', SW_SHOWNORMAL, ewNoWait, Code);
end;
