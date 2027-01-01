# Changelog

## 0.2.0 (2027-01-01)

The first release. Silentwrap is one program that turns a tested list of apps into packages for Intune, SCCM or any other tool. [The guide](https://github.com/mfadzli-cmd/Silentwrap/blob/main/docs/guide.md) shows how to use it.

It isn't signed yet, so Windows may warn you when you open the installer. Try each package on a few test PCs before everyone gets it.

- A window takes you through it in three steps: pick apps, set options, export. It has a light and a dark theme, and follows Windows unless you choose one.
- An installer puts it on your PC for you only, without administrator rights.
- `silentwrap make` downloads an app, checks it against the catalog, and makes a `.intunewin` file with its settings, an SCCM source folder with a script that creates the application, or a plain folder.
- The catalog has ten apps: 7-Zip, Acrobat Reader, Chrome, KeePassXC, Firefox, Notepad++, PuTTY, VLC, WinZip and Zoom. Each one is installed, updated from an older version and uninstalled on a Windows machine before it goes in.
- Every night, GitHub looks for new versions of the apps, tests them, and proposes the ones that pass for the catalog.
- Silentwrap gets the newest app list by itself, so a new app version doesn't need a new Silentwrap. It only uses a list with our signature.
- You can use your own `.msi` or `.exe` installer for an app that isn't in the list, with extra settings such as a licence key.
- Apps have their own options, such as leaving out the desktop shortcut or adding a WinZip licence file.
- Packages hold the vendor's installer and two short batch files. They need nothing else on the PCs being patched.
- By default a package only updates PCs that already have the app. `--everyone` also installs it where it's missing.
- `silentwrap check` tries every address the apps need. When a download is blocked, Silentwrap says how, writes the request to send to your security team, and lets you use a file you downloaded yourself.
- Company proxies that accept your Windows account need no setup.

## 0.1.0 (never released)

The [PowerShell version](docs/powershell-version.md).

The first version: give Silentwrap an app, and get an Intune package that has already been tested.

### Highlights

- **An installer.** `SilentwrapSetup.exe` installs Silentwrap for you only, without administrator rights, and adds it to the Start menu.
- **A window that says what to do.** The Home page asks what you want to do, and checks whether this PC is ready. If Windows Sandbox is off, one button turns it on.
- **An app catalog.** Pick a common app, or scan this PC for updates, and Silentwrap downloads the installer from the vendor.
- **A real test.** Every app is installed and uninstalled in Windows Sandbox before its `.intunewin` file is built.
- **Help with the last step.** "Add to Intune" lists each step in the admin center, with a Copy button for every value.

### Everything in this version

- An app catalog and a scan of installed apps. `Get-SWCatalogApp` lists about 40 common apps that are in the public winget catalog (`Data/Catalog.psd1`). `Get-SWCatalogInstaller` finds an app's newest version and installer in winget-pkgs, preferring a machine-wide MSI for the requested architecture, and caches the answer for 12 hours. `Save-SWCatalogInstaller` downloads the installer from the vendor's address over https and deletes it unless its SHA-256 matches the winget manifest. `Get-SWInstalledApp` reads Apps & features and, with `-CheckLatest`, says which catalog apps have an update. The window has an App catalog tab for all of this: scan, see the updates first, then download and package in one click, with the winget manifest's silent switches filled in for an installer Silentwrap doesn't recognise.
- `Show-Silentwrap` opens a WPF window for the whole flow: choose or drop an installer, check the details, package and test with visible progress, then add it to Intune. Runs happen in a background runspace, so the window stays responsive, and Cancel stops the run and closes Windows Sandbox. My packages lists the packages in the output folder. It remembers the output folder and test options in `settings.json`, which never holds secrets. `Start-Silentwrap.cmd` opens it with a double-click.
- Optional AI assist with your own key (Anthropic, OpenAI or Azure OpenAI). `Set-SWAIConfiguration` and `Get-SWAIConfiguration` set it up and test it. The key is encrypted with Windows DPAPI for the current user, or kept in a SecretManagement vault or an environment variable, and never written to settings, logs or reports. `Get-SWAISuggestion` sends facts about an installer (never the file) with Silentwrap's research skill (`Data/AI/research-switches.md`). It accepts only switches that pass the safety rules (`Data/AI/Safety.psd1`). `Invoke-Silentwrap -AIAssist` and `New-SWPackage -AISuggestion` use the suggestion, and the Sandbox test still proves it. The report labels the switches as AI-suggested and lists the provider, model, reasoning, sources and the facts that were sent. In the window, the AI assist tab holds the settings, and the Review step has an Ask AI button that shows what will be sent before it sends anything.
- An AI fix loop. `Get-SWAIFixSuggestion` sends a failed test's evidence (the switches tried, exit codes, the Add or Remove Programs entries and log excerpts, with user and computer names replaced) with Silentwrap's diagnose skill (`Data/AI/diagnose-failure.md`) and returns a diagnosis and new switches. Switches that already failed are rejected, and AI gets at most 3 fix attempts per package (`MaxFixAttempts` in `Data/AI/Safety.psd1`). `Invoke-Silentwrap -AIFix` repeats diagnose, rebuild and test until a test passes. `New-SWPackage -AISuggestion` with a fix keeps the earlier attempts in `silentwrap.json` and their test runs in `Tests`, and the report gets an AI fix section and an Earlier attempts table. In the window, a failed result has an Ask AI to fix button, and a check box retries automatically.
- Google Gemini as an AI assist provider (`Set-SWAIConfiguration -Provider Gemini`, key in `SILENTWRAP_GEMINI_KEY` or saved with DPAPI, default model `gemini-4-argon`, Grounding with Google Search for web research). The AI assist tab names the key box after the chosen provider and says which key starts with what, and a key pasted under the wrong provider is refused with the right one named.
- When an executable has no version of its own (many NSIS installers, such as VLC), `Get-SWInstallerInfo` takes the version and name from the file name (`vlc-3.0.24-win64.exe` gives `vlc` 3.0.24) and adds a note saying so.
- In the window, a missing version is highlighted after Identify, and Package and test asks for it in plain words instead of failing. Testing in Windows Sandbox when the feature is off offers to turn it on (one UAC prompt), and the Local test host offers to reopen Silentwrap as administrator. The window and `Start-Silentwrap.cmd` say that Sandbox tests need no administrator rights.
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
