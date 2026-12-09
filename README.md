# Silentwrap

**Other tools guess the switches. Silentwrap proves them.**

Silentwrap turns a Windows installer (`.msi` or `.exe`) into an Intune Win32 app package that has already been tested. It works out the silent install and uninstall commands, runs them in Windows Sandbox, checks that the app is detected after install and gone after uninstall, and only then builds the `.intunewin` package, the Intune fields and a test report.

> **Status:** early work in progress. Nothing here is ready to use yet.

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
- [PSAppDeployToolkit](https://github.com/PSAppDeployToolkit/PSAppDeployToolkit): the deployment framework Silentwrap generates scripts for

## License

[MIT](LICENSE)
