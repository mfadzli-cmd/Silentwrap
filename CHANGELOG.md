# Changelog

## Unreleased

### Added

- `Show-Silentwrap` opens a WPF window for the whole flow: choose or drop an installer, review the detected type, evidence and switches (and change them), package and test with a live log and progress, then open the package folder or report, or copy the Intune settings. Runs happen in a background runspace, so the window stays responsive, and Cancel stops the run and closes Windows Sandbox. A History tab lists the packages in the output folder. It remembers the output folder and test options in `settings.json`, which never holds secrets. `Start-Silentwrap.cmd` opens it with a double-click.
- Optional AI assist with your own key (Anthropic, OpenAI or Azure OpenAI). `Set-SWAIConfiguration` and `Get-SWAIConfiguration` set it up and test it. The key is encrypted with Windows DPAPI for the current user, or kept in a SecretManagement vault or an environment variable, and never written to settings, logs or reports. `Get-SWAISuggestion` sends facts about an installer (never the file) with Silentwrap's research skill (`Data/AI/research-switches.md`). It accepts only switches that pass the safety rules (`Data/AI/Safety.psd1`). `Invoke-Silentwrap -AIAssist` and `New-SWPackage -AISuggestion` use the suggestion, and the Sandbox test still proves it. The report labels the switches as AI-suggested and lists the provider, model, reasoning, sources and the facts that were sent. In the window, the AI assist tab holds the settings, and the Review step has an Ask AI button that shows what will be sent before it sends anything.
- An AI fix loop. `Get-SWAIFixSuggestion` sends a failed test's evidence (the switches tried, exit codes, the Add or Remove Programs entries and log excerpts, with user and computer names replaced) with Silentwrap's diagnose skill (`Data/AI/diagnose-failure.md`) and returns a diagnosis and new switches. Switches that already failed are rejected, and AI gets at most 3 fix attempts per package (`MaxFixAttempts` in `Data/AI/Safety.psd1`). `Invoke-Silentwrap -AIFix` repeats diagnose, rebuild and test until a test passes. `New-SWPackage -AISuggestion` with a fix keeps the earlier attempts in `silentwrap.json` and their test runs in `Tests`, and the report gets an AI fix section and an Earlier attempts table. In the window, a failed result has an Ask AI to fix button, and a check box retries automatically.

### Fixed

- Stopping a run with the Local test host now ends the test process too, as it already did for Windows Sandbox.

## 0.1.0 (not yet tagged)

The first complete version: installer to tested Intune package.

### Added

- `Get-SWInstallerInfo` identifies MSI, WiX Burn, NSIS, Inno Setup and InstallShield installers from markers in the file. It shows the evidence and a confidence level, and gives the vendor-documented silent switches. Unrecognised installers are reported as Unknown, with no guessed switches.
- `New-SWPackage` creates a PSAppDeployToolkit 4.1.8 package with PSADT's own template and fills in install, uninstall and repair. It uses the PowerShell parser, and all installer metadata is quoted.
- `Test-SWPackage` proves a package in Windows Sandbox: install, detect, uninstall, detect gone. The detection rule is the MSI ProductCode, or a registry rule on the uninstall entry the install created. When an app registers under another name, the uninstall step is corrected and the whole test runs again. A `Local` test host runs the same proof on disposable machines such as CI runners.
- `New-SWIntuneWin` builds the `.intunewin` with Microsoft's IntuneWinAppUtil 1.8.7. It is pinned by commit and SHA256, and its signature is checked before every use. Only a package that passed and hasn't changed since is built.
- `Export-SWReport` writes `report.md` for change requests and `intune.json` with Microsoft Graph `win32LobApp` property names.
- `Invoke-Silentwrap` runs all five steps in one command. It prints one status line per step, a progress bar during the test, and a PASSED or FAILED summary. `-Quiet` turns the status lines off.
- `Test-SWPrerequisite` checks that a PC can run Silentwrap (Windows edition, virtualization, the Windows Sandbox feature, an open Sandbox, the execution policy, the cached tools and the download sites) and says how to fix each problem.
- A Release workflow: tagging `v<version>` builds the module ZIP and its SHA256, creates the GitHub release from the CHANGELOG, and publishes to the PowerShell Gallery. `build/Invoke-SandboxSmokeTest.ps1` proves every test installer in Windows Sandbox before a release.
- 7-Zip's own `.exe` installer is recognised (`/S` to install and uninstall).
- `-InstallArguments` and `-UninstallArguments` on `New-SWPackage` and `Invoke-Silentwrap` package an installer Silentwrap doesn't recognise, with switches from the vendor's documentation. Silentwrap still doesn't guess: the report says the switches came from the user, and the test proves them.
- CI on GitHub's Windows runners in Windows PowerShell 5.1 and PowerShell 7. It runs unit tests, integration tests on real installers with the real PSADT and IntuneWinAppUtil, PSScriptAnalyzer, and an end-to-end job that installs and uninstalls four real apps.

### Found by testing real apps

- The NSIS uninstaller hands over to a copy of itself and exits at once. The generated uninstall now waits for child processes.
- Apps often register under a different name and version than their installer reports (Notepad++ "8.991" registers as "Notepad++ (64-bit x64)" 8.9.9.1). The uninstall name is corrected by test, and the Intune version and publisher use the registered values.
- Both real `.exe` installers tested in Windows Sandbox needed that correction, so it now happens inside the same test run, before the uninstall, instead of in a second full run. Silentwrap checks that the corrected package is byte for byte the script that ran, and falls back to a second run if not.
- An executable's version text can differ from its version numbers (Notepad++ 8.9.9.1 says "8.991"), which put the wrong version in the package folder name. When the text is a plain version that disagrees with the numbers, the numbers are used, and a note says so.
- Windows PowerShell 5.1 puts an internal "System error" in a caller's `-ErrorVariable` after `Select-Object -First`, so the module doesn't use it.
