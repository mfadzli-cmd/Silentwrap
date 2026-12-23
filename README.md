# Silentwrap

[![CI](https://github.com/mfadzli-cmd/Silentwrap/actions/workflows/ci.yml/badge.svg)](https://github.com/mfadzli-cmd/Silentwrap/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![PowerShell 5.1 | 7](https://img.shields.io/badge/PowerShell-5.1%20%7C%207-5391FE)
![Windows 10 | 11](https://img.shields.io/badge/Windows-10%20%7C%2011-0078D6)

**Package apps for Intune, already tested.**

Give Silentwrap an app. It works out the silent install command, proves that install *and* uninstall really work in a throwaway copy of Windows, and makes the `.intunewin` file you upload to Intune. Free and open source.

![The Silentwrap home page: package a common app, package your own installer, or find apps to update](docs/images/home.png)

## Get started

1. Download **[SilentwrapSetup.exe](https://github.com/mfadzli-cmd/Silentwrap/releases/latest/download/SilentwrapSetup.exe)** and open it. It installs for you only and needs no administrator rights. (It isn't signed yet, so Windows may warn you: see [Troubleshooting](#troubleshooting).)
2. Open **Silentwrap** from the Start menu.
3. Look at **Is this PC ready?** on the Home page. If Windows Sandbox is off, Silentwrap can turn it on for you. That needs administrator permission once, and a restart.

You need Windows 10 or 11 **Pro, Enterprise or Education** (Windows Home has no Windows Sandbox), and internet access the first time.

Prefer not to install anything? Download the source as a ZIP, extract it and double-click `Start-Silentwrap.cmd`. Prefer commands? See [Using Silentwrap from PowerShell](docs/powershell.md).

## Use it

**1. Choose an app.** Pick one of about 40 common apps from the catalog, and Silentwrap downloads the newest version from the vendor. Or choose your own `.exe` or `.msi`. Or scan your PC to see which apps have an update.

![The app catalog after a scan, with the apps that have an update at the top](docs/images/catalog.png)

**2. Click Package and test.** Silentwrap fills in the name, version and silent switches. It then installs the app in Windows Sandbox, checks that it's there, uninstalls it and checks that it's gone. Nothing is installed on your PC.

![A package that passed the test](docs/images/package-result.png)

**3. Add it to Intune.** Silentwrap shows each step in the Intune admin center, with a Copy button for every value, including the detection rule.

![The steps and values to add the app to Intune](docs/images/intune-steps.png)

If Silentwrap doesn't recognise an installer, it says so instead of guessing. You enter the switches from the vendor's documentation, or let [your own AI key](docs/ai-assist.md) look them up, and the test shows whether they work.

## Common questions

**Can it break my PC?** The app is only ever installed inside Windows Sandbox, which Windows deletes afterwards.

**Do I need to be an administrator?** No, except once if Windows Sandbox still has to be turned on.

**What does it send out?** Nothing about you or your PC. It downloads two packaging tools and, if you use the catalog, app details and installers. AI assist is off unless you add your own key. See [Trust and safety](docs/how-it-works.md#trust-and-safety).

**Does it cost anything?** No. Silentwrap is free under the MIT licence, and needs no account.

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

## Tested with

These installers are packaged, installed and uninstalled for real by the end-to-end tests on every change (Local test host on GitHub's Windows runners). Some were also run in Windows Sandbox on a physical PC:

| App | Installer | Type | Windows Sandbox | Notes |
|---|---|---|---|---|
| Notepad++ 8.9.9.1 | `.exe` | NSIS | Passed | Registers under another name, so the uninstall step is corrected during the test |
| Notepad++ 8.9.9.1 | `.msi` | MSI | Passed | Detection by ProductCode |
| VLC 3.0.24 | `.exe` | NSIS | Not yet | Has no version inside, so it's read from the file name |
| WinMerge 2.16.60.2 | `.exe` | Inno Setup | Passed | Registers under another name, so the uninstall step is corrected during the test |
| WiX 7.0.1 Additional Tools | `.exe` | WiX Burn | Not yet | |

The integration tests also check the detection of the 7-Zip `.exe` and `.msi` on every change.

## What it doesn't do yet

- **It doesn't upload to Intune or keep apps updated by itself.** You package an app when you choose to, and add it to Intune with the steps Silentwrap shows you.
- **It packages one app at a time.**
- **InstallShield InstallScript** projects need a recorded response file. Silentwrap gives the Basic MSI switches, and the test shows whether they work.
- **Installer formats beyond the six above** are reported as Unknown. Enter the vendor's documented switches to package them anyway.
- **Architecture** is set to x64 only, because the test runs on 64-bit Windows. The minimum OS is left for you to choose.
- **Per-user installs** (apps that register only under HKCU) are reported and fail the test, because Intune installs in the system context.
- **Reboots:** exit codes 3010 and 1641 count as success with a reboot required. The test doesn't restart the Sandbox.

## Troubleshooting

Start with **Is this PC ready?** on the Home page (in PowerShell: `Test-SWPrerequisite`). It checks the Windows edition, virtualization, Windows Sandbox and the download sites, and says how to fix what's missing.

| Problem | What to do |
|---|---|
| "Windows protected your PC" when you open the installer | The installer isn't signed yet. Check that you downloaded it from this repository's Releases page, then click **More info** and **Run anyway**. If your organisation blocks unsigned apps, use the ZIP or PowerShell instead. |
| "Windows Sandbox is not turned on" | Turn on the **Windows Sandbox** optional feature (Windows 10 or 11 Pro, Enterprise or Education), with virtualization enabled in the BIOS or UEFI, and restart. Windows Home doesn't have Windows Sandbox. |
| "Windows Sandbox is already running" | Windows allows one Sandbox at a time. Close the open one and run again. |
| "...cannot be loaded because running scripts is disabled" | Run `Set-ExecutionPolicy -Scope Process -ExecutionPolicy RemoteSigned` in that window. |
| "...is not digitally signed" after downloading a ZIP | Unblock the files: `Get-ChildItem -Recurse \| Unblock-File`. |
| The test times out | The installer may be waiting for input, or downloading. Check `Tests\<run id>\results\progress.json` and the PSADT log. For installers that download during install, add `-AllowNetwork`. Raise the limit with `-TimeoutMinutes`. |
| Install exits with 1603, or the detection rule doesn't find the app | Open the logs in `Tests\<run id>\results\logs`. The report lists what the install added to Add or Remove Programs. |
| "...registered itself for the current user only" | The installer made a per-user install. Look for a vendor switch for an all-users install, and give it with `-InstallArguments`. |

## Learn more

- [Using Silentwrap from PowerShell](docs/powershell.md)
- [How Silentwrap works](docs/how-it-works.md): installer types, the test, trust and safety
- [AI assist](docs/ai-assist.md): bring your own key

## What comes next

- recipes, so next month's version of an app can be packaged in one step
- packaging several apps in one go
- the `wsb.exe` test host for Windows 11 24H2 and later
- optional upload to Intune through Microsoft Graph

The full plan is in [docs/PLAN.md](docs/PLAN.md).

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
