# Silentwrap

**Other tools guess the switches. Silentwrap proves them.**

Silentwrap turns a Windows installer (`.msi` or `.exe`) into an Intune Win32 app package that has already been tested. It works out the silent install and uninstall commands, runs them in Windows Sandbox, checks that the app is detected after install and gone after uninstall, and only then builds the `.intunewin` package, the Intune fields and a test report.

> **Status:** early work in progress. Nothing here is ready to use yet. Phases 1 to 4 of 5 (detection, PSADT package generation, testing, `.intunewin` and report) are built; see [the plan](docs/PLAN.md).

## How it works

1. **Detect.** Silentwrap reads the installer to find out how it was built (MSI, Inno Setup, NSIS, WiX Burn, InstallShield and others) and picks the documented silent switches for it.
2. **Suggest.** For installers it can't recognise, you can let an AI model suggest commands, using your own API key. Its suggestions follow the same rules as the built-in ones.
3. **Prove.** Silentwrap installs the app silently in a disposable Windows Sandbox, checks the detection rule, uninstalls it and checks again. A wrong command can't harm your PC.
4. **Package.** Only a package that passed the test is built. You get the `.intunewin` file, the install and uninstall commands, the detection rule, and a test report with exit codes and logs you can attach to a change request.

## Planned scope

- [PSAppDeployToolkit](https://psappdeploytoolkit.com) v4 scripts, so the output is the format most Intune admins already know
- Windows Sandbox testing with a test report
- Optional AI suggestions with your own API key, always checked by a real test
- Recipes, so next month's version of an app can be re-packaged in one step
- `IntuneWinAppUtil.exe` downloaded from Microsoft's own repository and checked for Microsoft's signature, never bundled

## Related projects

Silentwrap builds on ideas from the community. If you only need switches or a quick `.intunewin`, these are excellent:

- [SwitchHunt](https://github.com/deadarcher/SwitchHunt): installer analysis in the browser
- [intunewin-contextprep](https://github.com/imabdk/intunewin-contextprep): right-click packaging
- [IntunePrepTool](https://github.com/rink-turksma/IntunePrepTool): packaging and upload to Intune
- [SwitchCraft](https://github.com/FaserF/SwitchCraft): packaging assistant with switch detection
- [PSAppDeployToolkit](https://github.com/PSAppDeployToolkit/PSAppDeployToolkit): the deployment framework Silentwrap generates scripts for

## Development

Silentwrap is a PowerShell module for Windows PowerShell 5.1 and PowerShell 7.

```powershell
Import-Module ./Silentwrap/Silentwrap.psd1
Get-SWInstallerInfo -Path .\setup.exe
$package = New-SWPackage -Path .\setup.exe -OutputPath C:\Packages
$package | Test-SWPackage            # prove it in Windows Sandbox
$package | New-SWIntuneWin           # only builds a package that passed
$package | Export-SWReport           # report.md and intune.json
```

`New-SWPackage` and `Test-SWPackage` need Windows. `Test-SWPackage` needs the Windows Sandbox optional feature (Windows 10 or 11 Pro, Enterprise or Education). The first time `New-SWPackage` runs, it saves the pinned PSAppDeployToolkit version from the PowerShell Gallery to `%LOCALAPPDATA%\Silentwrap`. The first time `New-SWIntuneWin` runs, it downloads the pinned `IntuneWinAppUtil.exe` from [Microsoft's repository](https://github.com/microsoft/Microsoft-Win32-Content-Prep-Tool) to the same place, and checks its SHA256 and Microsoft signature before every use. IntuneWinAppUtil is Microsoft software under Microsoft's own license terms; it is not part of Silentwrap.

Run the tests and the script analyzer:

```powershell
./build/Invoke-Tests.ps1                     # unit tests
./build/Invoke-Tests.ps1 -Tag Integration    # real installers (pinned by SHA256) and real PSADT packages
./build/Invoke-Analyzer.ps1                  # PSScriptAnalyzer
```

GitHub Actions runs all three on Windows, in both Windows PowerShell 5.1 and PowerShell 7. It also runs an end-to-end job that packages real installers and proves them on the throwaway runner with the `Local` test host, because GitHub's runners cannot run Windows Sandbox.

## License

[MIT](LICENSE)
