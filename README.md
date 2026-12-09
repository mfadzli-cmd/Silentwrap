# Silentwrap

**Other tools guess the switches. Silentwrap proves them.**

Silentwrap turns a Windows installer (`.msi` or `.exe`) into an Intune Win32 app package that has already been tested. It works out the silent install and uninstall commands, runs them in Windows Sandbox, checks that the app is detected after install and gone after uninstall, and only then builds the `.intunewin` package, the Intune settings and a test report.

> **Status:** version 0.1.0, the first complete version. Every step is tested on GitHub's Windows runners, including real installs of real apps. The Windows Sandbox test host still needs a check on a physical Windows PC before the release is tagged. See [the plan](docs/PLAN.md) and the [changelog](CHANGELOG.md).

## What you get

For each installer, Silentwrap creates one folder:

```text
C:\Packages\Notepad_8.991\
    Package\                     the PSAppDeployToolkit v4 package (the content of the .intunewin)
    Output\Notepad_8.991.intunewin
    report.md                    the test report, for a change request
    intune.json                  the Intune app settings, with Microsoft Graph property names
    silentwrap.json              everything Silentwrap detected, generated and tested
    Tests\<run id>\results\      the test result and the PSADT and MSI logs
```

## Requirements

- Windows 10 or 11 Pro, Enterprise or Education, with the **Windows Sandbox** optional feature turned on
- Windows PowerShell 5.1 or PowerShell 7
- Internet access the first time, to download the pinned PSAppDeployToolkit and IntuneWinAppUtil versions

You don't need to run PowerShell as an administrator. The installer only ever runs inside the Sandbox.

## Quick start

```powershell
git clone https://github.com/mfadzli-cmd/Silentwrap.git
cd Silentwrap
Set-ExecutionPolicy -Scope Process -ExecutionPolicy RemoteSigned   # this window only
Import-Module .\Silentwrap\Silentwrap.psd1

Invoke-Silentwrap -Path C:\Installers\npp.8.9.9.1.Installer.x64.exe -OutputPath C:\Packages -Verbose
```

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

## An example

This is part of a report from the CI run that packaged Notepad++ 8.9.9.1 (NSIS installer):

> **Result: Passed.** Tested on a disposable machine (Local test host).
>
> | Step | Exit code | Outcome | Seconds |
> |---|---|---|---|
> | Install | 0 | Success | 11.1 |
> | Uninstall | 0 | Success | 7.7 |
>
> - Detection rule after install: **found** (expected: found)
> - Detection rule after uninstall: **not found** (expected: not found)
> - The app registered in Add or Remove Programs as 'Notepad++ (64-bit x64)', not 'Notepad++'. Silentwrap corrected the uninstall step and ran the whole test again; this report is for the second run.

The version information in the Notepad++ installer says "Notepad++", version "8.991". The app registers as "Notepad++ (64-bit x64)", version "8.9.9.1". A tool that only reads the installer would have produced an uninstall command that finds nothing. The test caught the difference, and Silentwrap fixed the command and proved it again.

## How it works

### 1. Identify the installer

Silentwrap reads the file's headers and searches it for markers of each installer type. It doesn't run the installer to find out. The result lists every marker it found and where, with a confidence level.

| Type | Recognised by | Silent install | Silent uninstall |
|---|---|---|---|
| MSI | Compound file header, Property table | PSADT's `REBOOT=ReallySuppress /QN` | by ProductCode |
| WiX Burn | `.wixburn` PE section | `/quiet /norestart` | `/uninstall /quiet /norestart` |
| NSIS | NSIS header signature | `/S` | `/S` (and waits for the uninstaller's hand-off) |
| Inno Setup | Setup data header, loader table | `/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP-` | `/VERYSILENT /SUPPRESSMSGBOXES /NORESTART` |
| InstallShield | InstallShield markers | `/s /v"/qn REBOOT=ReallySuppress"` (Basic MSI) | from the uninstall registry entry |

Each switch comes from the vendor's documentation, which [the rules file](Silentwrap/Data/InstallerRules.psd1) links to. An installer that matches none of these is reported as **Unknown**, and Silentwrap stops. It doesn't guess.

### 2. Generate the package

Silentwrap creates the package with PSAppDeployToolkit's own `New-ADTTemplate`. It then changes only the `$adtSession` values and the install, uninstall and repair sections of `Invoke-AppDeployToolkit.ps1`, using the PowerShell parser rather than text search. Product names, publishers and file names from the installer are always written as quoted text, so a hostile name can't inject code.

### 3. Prove it in Windows Sandbox

Silentwrap starts a Sandbox with networking, clipboard and printer sharing turned off. The package is mapped read-only. A test script inside the Sandbox:

1. records the uninstall entries in the registry
2. installs with the same command Intune uses: `Invoke-AppDeployToolkit.exe -DeploymentType Install -DeployMode Silent`
3. finds the entry the install added, and makes the detection rule from it (for an MSI, the ProductCode)
4. checks that the rule finds the app
5. uninstalls the same way
6. checks that the rule no longer finds it, and lists anything still left in Add or Remove Programs

If the app registered under a different name than expected, Silentwrap corrects the uninstall step and runs the whole test again.

### 4. Build only what passed

`Test-SWPackage` saves a hash of the package. `New-SWIntuneWin` refuses to build when the last test failed or the package has changed since. Microsoft's `IntuneWinAppUtil.exe` is downloaded at a pinned version and checked before every use.

### 5. Report

`report.md` covers:

- the result, exit codes and timings
- both detection checks
- the detection rule in plain words
- the Intune settings
- the evidence for the installer type
- the generated code and the log files

`intune.json` holds the same Intune settings with the property names of Microsoft Graph's `win32LobApp`. Silentwrap uploads nothing.

## Trust and safety

- **Nothing third-party is bundled or committed.**
  - PSAppDeployToolkit 4.1.8 is saved from the PowerShell Gallery and checked for its version and GUID.
  - IntuneWinAppUtil 1.8.7 is downloaded from [Microsoft's repository](https://github.com/microsoft/Microsoft-Win32-Content-Prep-Tool) at a fixed commit. Its SHA256 and its Authenticode signature (valid, from Microsoft Corporation) are checked before every use.
- **Installer metadata is treated as untrusted.** It is quoted in scripts and escaped in reports, and tests check hostile names.
- **The installer never runs on your PC.** Only the disposable Sandbox runs it, with networking off unless you pass `-AllowNetwork`.
- **The `Local` test host is for throwaway machines only.** It installs on the machine itself, so it runs only where `SILENTWRAP_DISPOSABLE_MACHINE=1` is set, and only as an administrator. GitHub's runners use it because they can't run Windows Sandbox.
- **The generated script is not signed.** Editing PSADT's signed template invalidates its signature, so Silentwrap removes the signature block and says so. Sign the script if your organisation requires it.

## Limitations

- **InstallShield InstallScript** projects need a recorded response file. Silentwrap gives the Basic MSI switches, and the test shows whether they work.
- **Installer formats beyond the five above** are reported as Unknown. For example, 7-Zip's `.exe` uses 7-Zip's own format.
- **Architecture** is set to x64 only, because the test runs on 64-bit Windows. The minimum OS is left for you to choose.
- **Per-user installs** (apps that register only under HKCU) are reported and fail the test, because Intune installs in the system context.
- **Reboots:** exit codes 3010 and 1641 count as success with a reboot required. The test doesn't restart the Sandbox.
- **One test at a time:** Windows allows only one Sandbox at a time.

## After version 0.1

In the order planned in [docs/PLAN.md](docs/PLAN.md):

1. a WPF GUI that calls the same commands
2. optional AI suggestions for unknown installers, with your own API key, always proven by the same test
3. recipes, so next month's version of an app can be packaged in one step
4. the `wsb.exe` test host for Windows 11 24H2 and later
5. optional upload to Intune through Microsoft Graph

## Related projects

Silentwrap builds on ideas from the community. If you only need switches or a quick `.intunewin`, these are excellent:

- [SwitchHunt](https://github.com/deadarcher/SwitchHunt): installer analysis in the browser
- [intunewin-contextprep](https://github.com/imabdk/intunewin-contextprep): right-click packaging
- [IntunePrepTool](https://github.com/rink-turksma/IntunePrepTool): packaging and upload to Intune
- [SwitchCraft](https://github.com/FaserF/SwitchCraft): packaging assistant with switch detection
- [PSAppDeployToolkit](https://github.com/PSAppDeployToolkit/PSAppDeployToolkit): the deployment framework Silentwrap generates scripts for

## Development

```powershell
./build/Invoke-Tests.ps1                     # unit tests (most also run in PowerShell 7 on macOS)
./build/Invoke-Tests.ps1 -Tag Integration    # real installers, real PSADT packages, real IntuneWinAppUtil
./build/Invoke-Analyzer.ps1                  # PSScriptAnalyzer
```

GitHub Actions runs these on Windows in both Windows PowerShell 5.1 and PowerShell 7. A separate end-to-end job runs `Invoke-Silentwrap` on four real installers on the throwaway runner: the Notepad++ `.exe` and MSI, WinMerge, and WiX Additional Tools. It uses the `Local` test host and uploads the reports.

## License

Silentwrap is under the [MIT](LICENSE) licence. It downloads and uses, but doesn't include:

- [PSAppDeployToolkit](https://github.com/PSAppDeployToolkit/PSAppDeployToolkit), under the LGPL-3.0
- Microsoft's [Win32 Content Prep Tool](https://github.com/microsoft/Microsoft-Win32-Content-Prep-Tool), under Microsoft's license terms
