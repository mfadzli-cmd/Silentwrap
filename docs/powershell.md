# Using Silentwrap from PowerShell

Everything the window does is also a command, for scripts and build agents.

## Install and run

```powershell
git clone https://github.com/mfadzli-cmd/Silentwrap.git
cd Silentwrap
Set-ExecutionPolicy -Scope Process -ExecutionPolicy RemoteSigned   # this window only
Import-Module .\Silentwrap\Silentwrap.psd1

Test-SWPrerequisite      # checks Windows Sandbox, virtualization and the rest, and says how to fix what's missing

Invoke-Silentwrap -Path C:\Installers\npp.8.9.9.1.Installer.x64.exe -OutputPath C:\Packages
```

While it runs, it prints one line per step and shows a progress bar during the Sandbox test:

```text
Silentwrap 0.1.0: npp.8.9.9.1.Installer.x64.exe
[1/5] Identify  Nsis installer, High confidence.
                Silent install switches: /S
[2/5] Package   Notepad++ 8.9.9.1: C:\Packages\Notepad_8.9.9.1
[3/5] Test      Installing and uninstalling in Windows Sandbox. This usually takes a few minutes.
                Passed: installed in 11.1 s, detected, uninstalled in 7.7 s, gone.
                Registered as 'Notepad++ (64-bit x64)', so the uninstall step was corrected.
[4/5] Build     C:\Packages\Notepad_8.9.9.1\Output\Notepad_8.9.9.1.intunewin
[5/5] Report    C:\Packages\Notepad_8.9.9.1\report.md

PASSED  Notepad++ 8.9.9.1 is ready for Intune. The settings to enter are in intune.json.
```

Add `-Quiet` to turn the status lines off in scripts, or `-Verbose` for more detail.

If you downloaded Silentwrap as a ZIP instead of cloning it, unblock the files first, or Windows refuses to load them: `Get-ChildItem -Recurse | Unblock-File`.

`Invoke-Silentwrap` runs five steps. Each step is also a command of its own:

| Step | Command | What it does |
|---|---|---|
| 1 | `Get-SWInstallerInfo` | Identifies the installer type and its documented silent switches, and shows the evidence |
| 2 | `New-SWPackage` | Creates a PSAppDeployToolkit v4 package with the install, uninstall and repair commands |
| 3 | `Test-SWPackage` | Installs, detects, uninstalls and detects again in Windows Sandbox |
| 4 | `New-SWIntuneWin` | Builds the `.intunewin`, only for a package that passed and hasn't changed since |
| 5 | `Export-SWReport` | Writes `report.md` and `intune.json` |

The result shows whether the package passed, where everything is, and the Intune settings:

```powershell
$result = Invoke-Silentwrap -Path .\setup.exe -OutputPath C:\Packages
$result.Passed
$result.IntuneApp | Format-List displayName, displayVersion, installCommandLine, uninstallCommandLine
```

Run `Get-Help <command> -Full` for every option.

## Package an app from the catalog, and see what needs updating

For common apps you don't need to find the installer yourself. Silentwrap has a catalog of about 40 apps (browsers, 7-Zip, Notepad++, VLC, Zoom, PDF readers, runtimes and more) that are in the public [winget catalog](https://github.com/microsoft/winget-pkgs). It reads the newest version's winget manifest, downloads the installer from the **vendor's own address** in it, and checks the file against the manifest's **SHA-256** before using it. A file that doesn't match is deleted. Then the installer is identified, packaged and tested like any other.

```powershell
Get-SWCatalogApp                                   # what's in the catalog
$vlc = Save-SWCatalogInstaller -Id VideoLAN.VLC    # newest VLC, from videolan.org, hash checked
Invoke-Silentwrap -Path $vlc.Path -OutputPath C:\Packages
```

To see which of these apps are on a PC, and which have a newer version:

```powershell
Get-SWInstalledApp -CheckLatest
Get-SWInstalledApp -CheckLatest | Where-Object Status -eq 'Update available' | Save-SWCatalogInstaller
```

The scan only reads Apps & features (the Uninstall registry keys). Nothing about the PC is sent anywhere; a version lookup only asks GitHub for the app's winget manifest. GitHub allows 60 lookups an hour from one computer and Silentwrap caches each answer for 12 hours, so this is rarely a limit. If it is (for example on a build agent), set `SILENTWRAP_GITHUB_TOKEN` to a GitHub token, which needs no permissions.

To add an app, add a line to [`Silentwrap/Data/Catalog.psd1`](../Silentwrap/Data/Catalog.psd1) with its winget identifier and the name it has in Apps & features.

## An installer Silentwrap doesn't recognise

Silentwrap never guesses switches. When it can't identify an installer, it stops after step 1. If the vendor documents silent switches (look for a "silent install", "unattended" or "deployment" guide), give them yourself and Silentwrap proves them in the Sandbox like any other:

```powershell
Invoke-Silentwrap -Path .\vendor-setup.exe -OutputPath C:\Packages `
    -AppName 'Vendor Tool' -AppVersion '4.2' `
    -InstallArguments '-silent -accepteula' -UninstallArguments '-silent'
```

The report says that the switches came from you, and the test result is the evidence that they work. The same parameters override the detected switches for a recognised installer, for example an InstallShield InstallScript project with a recorded response file.

If you think Silentwrap should recognise the installer, please [open an "installer not recognised" issue](https://github.com/mfadzli-cmd/Silentwrap/issues/new?template=installer-not-recognised.yml).
