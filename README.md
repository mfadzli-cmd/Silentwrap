# Silentwrap

[![CI](https://github.com/mfadzli-cmd/Silentwrap/actions/workflows/ci.yml/badge.svg)](https://github.com/mfadzli-cmd/Silentwrap/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![PowerShell 5.1 | 7](https://img.shields.io/badge/PowerShell-5.1%20%7C%207-5391FE)
![Windows 10 | 11](https://img.shields.io/badge/Windows-10%20%7C%2011-0078D6)

**Other tools guess the switches. Silentwrap proves them.**

Silentwrap turns a Windows installer (`.msi` or `.exe`) into an Intune Win32 app package that has already been tested. It works out the silent install and uninstall commands, runs them in Windows Sandbox, checks that the app is detected after install and gone after uninstall, and only then builds the `.intunewin` package, the Intune settings and a test report.

> **Status:** version 0.1.0, the first complete version. Every step is tested on GitHub's Windows runners, including real installs of real apps, and the Windows Sandbox test host has been checked on a physical Windows PC. See [the plan](docs/PLAN.md) and the [changelog](CHANGELOG.md).

## What you get

For each installer, Silentwrap creates one folder:

```text
C:\Packages\Notepad_8.9.9.1\
    Package\                     the PSAppDeployToolkit v4 package (the content of the .intunewin)
    Output\Notepad_8.9.9.1.intunewin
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

### Prefer a window?

`Show-Silentwrap` opens a window that does the same five steps without typing commands. Drop an installer on it, review what Silentwrap found and change the switches if you need to, then click **Package and test**. The window shows each step and the log while the Sandbox test runs, then opens the package folder or the report, or copies the Intune settings. The History tab lists the packages already in your output folder.

```powershell
Import-Module .\Silentwrap\Silentwrap.psd1
Show-Silentwrap
```

You can also double-click `Start-Silentwrap.cmd` in the repository folder. It works in Windows PowerShell 5.1 and PowerShell 7, and needs no AI or account.

### An installer Silentwrap doesn't recognise

Silentwrap never guesses switches. When it can't identify an installer, it stops after step 1. If the vendor documents silent switches (look for a "silent install", "unattended" or "deployment" guide), give them yourself and Silentwrap proves them in the Sandbox like any other:

```powershell
Invoke-Silentwrap -Path .\vendor-setup.exe -OutputPath C:\Packages `
    -AppName 'Vendor Tool' -AppVersion '4.2' `
    -InstallArguments '-silent -accepteula' -UninstallArguments '-silent'
```

The report says that the switches came from you, and the test result is the evidence that they work. The same parameters override the detected switches for a recognised installer, for example an InstallShield InstallScript project with a recorded response file.

If you think Silentwrap should recognise the installer, please [open an "installer not recognised" issue](https://github.com/mfadzli-cmd/Silentwrap/issues/new?template=installer-not-recognised.yml).

### Optional: let your own AI research the switches

Silentwrap works fully without AI. If you want help with installers it doesn't recognise, bring your own API key for **Anthropic**, **OpenAI** or **Azure OpenAI** (Azure keeps the traffic in your own tenant):

```powershell
Set-SWAIConfiguration -Provider Anthropic -ApiKey (Read-Host -AsSecureString -Prompt 'API key')
Invoke-Silentwrap -Path .\vendor-setup.exe -OutputPath C:\Packages -AIAssist
```

In the window, the same settings are on the **AI assist (optional)** tab, and the Review step gets an **Ask AI for the switches** button.

When a test fails, the AI can also read why and try again:

```powershell
Invoke-Silentwrap -Path .\vendor-setup.exe -OutputPath C:\Packages -AIAssist -AIFix
```

With `-AIFix`, a failed test of an `.exe` package goes to your AI provider with the switches tried, the exit codes, the Add or Remove Programs entries the install made, and excerpts of the PSADT and Windows Installer logs. It answers with a diagnosis and, when switches can fix it, new ones. Silentwrap rebuilds the package with them and tests again, at most 3 times for one package. Every attempt stays in the package and in the report's **Earlier attempts** table, and the `.intunewin` is built only after a test passes. In the window, a failed result shows an **Ask AI to fix** button (you see what will be sent, then click **Package and test** to try the fix), or tick **If the test fails, let AI fix the switches and test again** to retry without asking. `Get-SWAIFixSuggestion -PackageRoot <folder>` does one diagnosis on its own.

- **The AI follows skills that are kept in this repository.** [`Silentwrap/Data/AI/research-switches.md`](Silentwrap/Data/AI/research-switches.md) tells it to find the vendor's documented switches (on the web, if you allow it), to say when it doesn't know, and to answer in a fixed JSON format with its sources. [`diagnose-failure.md`](Silentwrap/Data/AI/diagnose-failure.md) tells it how to read a failed test, never to repeat switches that already failed, and to say when switches can't fix the problem. Improve them with a pull request like any other code.
- **The AI only suggests.** Its switches must pass [safety checks](Silentwrap/Data/AI/Safety.psd1) and are rejected if they chain commands, start another program, contain a URL or a path outside the package, or force a restart. Then they must pass the same Sandbox test. The report labels them **AI-suggested**, with the provider, model, reasoning and sources.
- **You see what is sent.** Only facts read from the installer are sent: its file name, size and SHA-256, the product name, version and publisher, and the markers Silentwrap found. For a fix, the test evidence is added, with user and computer names replaced. The installer file itself is never sent. `-WhatIf` and the window show what will be sent before anything is sent, and the report records it.
- **Your key stays yours.** By default it is encrypted by Windows (DPAPI) for your account on this PC, in `%LOCALAPPDATA%\Silentwrap\keys`. You can use a SecretManagement vault (`-Vault`) or an environment variable (`SILENTWRAP_ANTHROPIC_KEY` and so on) instead. The key is never written to settings, logs or reports. You pay your provider for what you use.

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
> - The app registered in Add or Remove Programs as 'Notepad++ (64-bit x64)', not 'Notepad++'. Silentwrap corrected the uninstall step during the test, before uninstalling, and checked that the package has the same script that ran.

The version information in the Notepad++ installer says "Notepad++", version "8.991". The app registers as "Notepad++ (64-bit x64)", version "8.9.9.1". A tool that only reads the installer would have produced an uninstall command that finds nothing. The test caught the difference, and Silentwrap fixed the command and proved the fixed version in the same run.

## Tested with

These installers are packaged, installed and uninstalled for real by the end-to-end tests on every change (Local test host on GitHub's Windows runners). Some were also run in Windows Sandbox on a physical PC:

| App | Installer | Type | Windows Sandbox | Notes |
|---|---|---|---|---|
| Notepad++ 8.9.9.1 | `.exe` | NSIS | Passed | Registers under another name, so the uninstall step is corrected during the test |
| Notepad++ 8.9.9.1 | `.msi` | MSI | Passed | Detection by ProductCode |
| WinMerge 2.16.60.2 | `.exe` | Inno Setup | Passed | Registers under another name, so the uninstall step is corrected during the test |
| WiX 7.0.1 Additional Tools | `.exe` | WiX Burn | Not yet | |

The integration tests also check the detection of the 7-Zip `.exe` and `.msi` on every change.

## How it works

### 1. Identify the installer

Silentwrap reads the file's headers and searches it for markers of each installer type. It doesn't run the installer to find out. The result lists every marker it found and where, with a confidence level.

| Type | Recognised by | Silent install | Silent uninstall |
|---|---|---|---|
| MSI | Compound file header, Property table | PSADT's `REBOOT=ReallySuppress /QN` | by ProductCode |
| WiX Burn | `.wixburn` PE section | `/quiet /norestart` | `/uninstall /quiet /norestart` |
| NSIS | NSIS header signature | `/S` | `/S` (and waits for the uninstaller's hand-off) |
| Inno Setup | Setup data header, loader table | `/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP-` | `/VERYSILENT /SUPPRESSMSGBOXES /NORESTART` |
| 7-Zip | 7-Zip installer version info | `/S` | `/S` (and waits for the uninstaller's hand-off) |
| InstallShield | InstallShield markers | `/s /v"/qn REBOOT=ReallySuppress"` (Basic MSI) | from the uninstall registry entry |

Each switch comes from the vendor's documentation, which [the rules file](Silentwrap/Data/InstallerRules.psd1) links to. An installer that matches none of these is reported as **Unknown**, and Silentwrap stops. It doesn't guess, but you can [give the switches yourself](#an-installer-silentwrap-doesnt-recognise).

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

If the app registered under a different name than expected (common for `.exe` installers), the test corrects the uninstall step in its copy of the package before step 5. Silentwrap then makes the same change to your package and checks that it is byte for byte the script that ran. If it isn't, Silentwrap runs the whole test again, so the result always belongs to the final script.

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
- **AI assist is off unless you turn it on, and never trusted.** AI-suggested and AI-fixed switches pass safety checks and the Sandbox test before anything is built, AI gets at most 3 fix attempts per package, and the report shows what was sent to the provider.
- **The generated script is not signed.** Editing PSADT's signed template invalidates its signature, so Silentwrap removes the signature block and says so. Sign the script if your organisation requires it.

## Limitations

- **InstallShield InstallScript** projects need a recorded response file. Silentwrap gives the Basic MSI switches, and the test shows whether they work.
- **Installer formats beyond the six above** are reported as Unknown. Give documented switches with `-InstallArguments` to package them anyway.
- **Architecture** is set to x64 only, because the test runs on 64-bit Windows. The minimum OS is left for you to choose.
- **Per-user installs** (apps that register only under HKCU) are reported and fail the test, because Intune installs in the system context.
- **Reboots:** exit codes 3010 and 1641 count as success with a reboot required. The test doesn't restart the Sandbox.
- **One test at a time:** Windows allows only one Sandbox at a time.

## Troubleshooting

Start with `Test-SWPrerequisite`. It checks the Windows edition, virtualization, the Windows Sandbox feature, a Sandbox that is already open, the execution policy and the download sites, and gives the fix for each problem.

| Problem | What to do |
|---|---|
| "Windows Sandbox is not turned on" | Turn on the **Windows Sandbox** optional feature (Windows 10 or 11 Pro, Enterprise or Education), with virtualization enabled in the BIOS or UEFI, and restart. Windows Home doesn't have Windows Sandbox. |
| "Windows Sandbox is already running" | Windows allows one Sandbox at a time. Close the open one and run again. |
| "...cannot be loaded because running scripts is disabled" | Run `Set-ExecutionPolicy -Scope Process -ExecutionPolicy RemoteSigned` in that window. |
| "...is not digitally signed" after downloading a ZIP | Unblock the files: `Get-ChildItem -Recurse \| Unblock-File`. |
| The test times out | The installer may be waiting for input, or downloading. Check `Tests\<run id>\results\progress.json` and the PSADT log. For installers that download during install, add `-AllowNetwork`. Raise the limit with `-TimeoutMinutes`. |
| Install exits with 1603, or the detection rule doesn't find the app | Open the logs in `Tests\<run id>\results\logs`. The report lists what the install added to Add or Remove Programs. |
| "...registered itself for the current user only" | The installer made a per-user install. Look for a vendor switch for an all-users install, and give it with `-InstallArguments`. |

## After version 0.1

In the order planned in [docs/PLAN.md](docs/PLAN.md):

1. ~~a WPF GUI that calls the same commands~~ (`Show-Silentwrap`, see [Prefer a window?](#prefer-a-window))
2. ~~optional AI suggestions for unknown installers, with your own API key, always proven by the same test~~ (see [Optional: let your own AI research the switches](#optional-let-your-own-ai-research-the-switches)), and ~~the AI reads a failed test's logs and proposes a fix~~ (`-AIFix`)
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

## Contributing

Bug reports, new installer rules and fixes are welcome. Please read [CONTRIBUTING.md](CONTRIBUTING.md) first; it explains how to run the tests and how to add an installer type. To report a security problem, follow [SECURITY.md](SECURITY.md) instead of opening an issue.

## Development

```powershell
./build/Invoke-Tests.ps1                     # unit tests (most also run in PowerShell 7 on macOS)
./build/Invoke-Tests.ps1 -Tag Integration    # real installers, real PSADT packages, real IntuneWinAppUtil
./build/Invoke-Analyzer.ps1                  # PSScriptAnalyzer
```

GitHub Actions runs these on Windows in both Windows PowerShell 5.1 and PowerShell 7. GitHub's runners can't run Windows Sandbox, so before a release, run `./build/Invoke-SandboxSmokeTest.ps1` on a Windows PC to package and prove every test installer in the Sandbox. See [Releasing](CONTRIBUTING.md#releasing). A separate end-to-end job runs `Invoke-Silentwrap` on four real installers on the throwaway runner: the Notepad++ `.exe` and MSI, WinMerge, and WiX Additional Tools. It uses the `Local` test host and uploads the reports.

## License

Silentwrap is under the [MIT](LICENSE) licence. It downloads and uses, but doesn't include:

- [PSAppDeployToolkit](https://github.com/PSAppDeployToolkit/PSAppDeployToolkit), under the LGPL-3.0
- Microsoft's [Win32 Content Prep Tool](https://github.com/microsoft/Microsoft-Win32-Content-Prep-Tool), under Microsoft's license terms
