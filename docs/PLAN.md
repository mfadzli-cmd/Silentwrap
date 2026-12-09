# Silentwrap plan (v0.1)

> **Status:** agreed on 2026-12-09. Each decision lists the options that were considered, the recommendation and the choice.

## Goal of v0.1

Take one installer (`.msi` or `.exe`), work out how to install and uninstall it silently, prove that in Windows Sandbox, and only then build the Intune package, the Intune fields and a test report.

Not in v0.1: the GUI, AI suggestions, recipes, uploading to Intune. They are planned after the MVP works (see [After the MVP](#after-the-mvp)).

---

## Decision 1: Stack

| | Option | For | Against |
|---|---|---|---|
| **A** | **PowerShell module, command line first; WPF GUI after the MVP** | Same language Intune admins read and audit. Runs on Windows PowerShell 5.1 and PowerShell 7. Easy to test with Pester. Can be published to the PowerShell Gallery. A GUI added later only calls the same commands. | No GUI in the first release. |
| B | PowerShell module plus a WinForms GUI in the MVP | Friendlier first demo. | Roughly doubles the MVP. GUI code is hard to test. Delays the part that matters: proving the switches. |
| C | C# (.NET 8) app with WPF or WinUI | Best GUI options, one `.exe`. | Needs the .NET runtime or a large self-contained exe. Unsigned exes get blocked by SmartScreen and endpoint protection in many companies. Admins can't read it as easily. PSADT and IntuneWinAppUtil are PowerShell and command-line tools anyway. |

**Recommendation: A.**

Compatibility rules for A:

- Every file runs on Windows PowerShell 5.1 and PowerShell 7 (no `??`, no ternary, no `ForEach-Object -Parallel`, no PS 7-only parameters).
- The module manifest sets `PowerShellVersion = '5.1'` and `CompatiblePSEditions = 'Desktop', 'Core'`.
- At runtime Silentwrap needs Windows. Parts that don't touch Windows APIs (reading installer bytes, generating scripts) also run in PowerShell 7 on macOS and Linux, so most tests can run on a developer's Mac.

**Choice:** A. PowerShell module, command line first; WPF GUI after the MVP.

---

## Decision 2: How the Sandbox test works

| | Option | For | Against |
|---|---|---|---|
| **A** | **Generated `.wsb` file, a test script that runs at logon, results written to a mapped folder that the host watches** | Works on Windows 10 and 11 Pro, Enterprise and Education with Windows Sandbox turned on. No extra tools. | The host has to poll for a results file. Only one Sandbox can run at a time. |
| B | The `wsb.exe` command line (Windows 11 24H2 and later): `wsb start`, `wsb exec`, `wsb stop` | Exit codes come back directly, no polling. | Leaves out Windows 10 and older Windows 11 builds. |
| C | A Hyper-V VM that is reverted to a checkpoint after each test | Any Windows image, can test reboots. | Needs a VM image and setup on every admin's PC. Much heavier. |

**Recommendation: A**, built behind a small "test host" interface so B can be added later as a faster path on 24H2.

How option A works:

1. **Run folder.** For each test Silentwrap creates `out/<app>/<run id>/` with three folders:
   - `package/`: the PSADT package (mapped read-only)
   - `harness/`: Silentwrap's in-Sandbox test script (mapped read-only)
   - `results/`: the only writable folder
2. **`.wsb` file.** Silentwrap writes `silentwrap.wsb` with those three mapped folders, networking off by default (`-AllowNetwork` turns it on for installers that download), clipboard and printer redirection off, a memory limit, and a `LogonCommand` that starts the test script with `powershell.exe -ExecutionPolicy Bypass -File`.
3. **Inside the Sandbox** the test script:
   1. records the uninstall registry keys (64-bit and 32-bit)
   2. runs `Invoke-AppDeployToolkit.exe -DeploymentType Install -DeployMode Silent` with a time limit, and records the exit code, time taken and PSADT log
   3. checks the detection rule
   4. compares the uninstall keys with step 1. The new key is the evidence for the detection rule of an `.exe` installer (name, version, publisher, uninstall string)
   5. runs the uninstall the same way and checks that the detection rule now fails
   6. writes `results/progress.json` after each step and `results/result.json` at the end (written to a temp file, then renamed, so the host never reads half a file)
4. **The host waits.** It starts `WindowsSandbox.exe silentwrap.wsb`, checks `results/` every 2 seconds and shows progress, until `result.json` appears or the time limit (default 30 minutes) runs out. Then it closes the Sandbox. If a Sandbox is already running it stops with a clear message, because Windows allows only one.

Exit codes 3010 and 1641 count as success with "reboot required" in the report.

**If the `.exe` installer registers under a different name than Silentwrap guessed**, Silentwrap updates the script with the name it saw and runs the full test again, so the report always belongs to the final script.

**A second test host, `Local`,** runs the same test script directly on the current machine. It refuses to run unless the machine is marked as disposable (for example the `CI` environment variable on a GitHub runner). GitHub's hosted runners can't run Windows Sandbox, so this is how CI proves the full install, detect, uninstall, detect-gone flow on a real installer.

**Choice:** A. Generated `.wsb`, results folder watched by the host, plus the `Local` test host for disposable machines.

---

## Decision 3: AI suggestions (built after the MVP)

| | Option | For | Against |
|---|---|---|---|
| **A** | **Bring your own key, several providers behind one interface: Anthropic, OpenAI, Azure OpenAI** | Many companies already have Azure OpenAI approved. People can use the provider they trust. | More code to test than a single provider. |
| B | Local model only (Ollama) | Nothing leaves the PC. | Weaker answers on less common installers. Needs a capable PC. |
| C | No AI, recipes only | Simplest. | Unknown installers stay unsolved. |

**Recommendation: A**, with Ollama as an extra provider later if people ask for it.

How the key is stored:

- Through [SecretManagement](https://learn.microsoft.com/powershell/utility-modules/secretmanagement/overview): the SecretStore vault by default, or any vault the admin already uses (Azure Key Vault, KeePass, 1Password and others).
- An environment variable (`SILENTWRAP_ANTHROPIC_KEY` and so on) for automation.
- Silentwrap never writes a key to its config, logs or reports, and redacts it from any error text.

What is sent: only facts about the installer (file name, size, hash, version info, the detected type and the evidence for it). Never the installer itself. The report shows exactly what was sent.

How the rules are written: the known switches per installer type and the safety rules live in one data file (`Silentwrap/Data/InstallerRules.psd1`). The built-in detection and the AI checker both use it. An AI answer must be JSON that matches a fixed schema, and is rejected if it:

- chains or redirects commands (`&`, `|`, `;`, `>`, backticks, `$(`)
- starts another shell or script host (`cmd`, `powershell`, `wscript` and so on)
- contains a URL or a path outside the package
- forces a reboot

An answer that passes the checks is still only a suggestion. It is labelled "AI-suggested" in the report and must pass the same Sandbox test as everything else.

**Choice:** A. Bring your own key, Anthropic, OpenAI and Azure OpenAI. Built after the MVP.

---

## MVP scope

Pick an installer → detect type and switches → generate PSADT v4 scripts → prove in Sandbox (install, detect, uninstall, detect gone) → build the `.intunewin` → show the Intune fields → write a test report.

### Commands

| Command | Does |
|---|---|
| `Get-SWInstallerInfo -Path` | Detects the installer type, with a confidence level and the evidence it found. Returns name, version, publisher, silent install and uninstall arguments, and for MSI the ProductCode and UpgradeCode. |
| `New-SWPackage -Path -OutputPath` | Creates a PSADT v4 package and fills in `Invoke-AppDeployToolkit.ps1`. |
| `Test-SWPackage -PackagePath [-TestHost Sandbox\|Local]` | Runs the proof described in Decision 2 and returns the result. |
| `New-SWIntuneWin -PackagePath` | Gets IntuneWinAppUtil (see below) and builds the `.intunewin`. |
| `Export-SWReport` | Writes `report.md` (test report) and `intune.json` (the Intune fields). |
| `Invoke-Silentwrap -Path` | Runs all of the above in order and stops if the test fails. No package is built from a failed test. |

### Installer types in v0.1

How each type is recognised, and the switches used. Each type's switches come from the vendor's own documentation, which `InstallerRules.psd1` links to.

| Type | Recognised by | Install | Uninstall |
|---|---|---|---|
| MSI | File header and the MSI Property table | `msiexec /i … /qn /norestart` (through PSADT's `Start-ADTMsiProcess`) | by ProductCode |
| Inno Setup | "Inno Setup" markers in the file and its version info | `/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP-` | `unins000.exe` from the uninstall key, same switches |
| NSIS | The NSIS header signature in the installer data | `/S` | uninstaller from the uninstall key with `/S` |
| WiX Burn | The `.wixburn` section in the PE file | `/quiet /norestart` | `/uninstall /quiet /norestart` |
| InstallShield | InstallShield markers in the file and version info | Basic MSI: `/s /v"/qn REBOOT=ReallySuppress"`. InstallScript needs a recorded response file, so it is reported as low confidence. | from the uninstall key |
| Unknown | none of the above | not guessed: reported as unknown (AI suggestions cover this later) | |

Detection reads the file in chunks, so large installers don't load into memory.

### Intune fields

Name, publisher, version, description, install and uninstall commands (`Invoke-AppDeployToolkit.exe -DeploymentType Install -DeployMode Silent` and the uninstall form), install behaviour (System), return codes, detection rule (MSI ProductCode, or the registry rule found in the Sandbox), and requirements (architecture, minimum Windows version).

### IntuneWinAppUtil

- Downloaded from [microsoft/Microsoft-Win32-Content-Prep-Tool](https://github.com/microsoft/Microsoft-Win32-Content-Prep-Tool) at a pinned release tag.
- Checked against a pinned SHA256 hash, and its Authenticode signature must be valid and signed by Microsoft Corporation.
- Cached in `%LOCALAPPDATA%\Silentwrap\tools\<version>\`. Never committed, never bundled.

### PSAppDeployToolkit

Silentwrap doesn't bundle PSADT. It installs the PSAppDeployToolkit module from the PowerShell Gallery at a pinned version and uses PSADT's own `New-ADTTemplate` to create the package folder, then fills in the generated `Invoke-AppDeployToolkit.ps1`.

---

## Phases

Each phase ends with passing tests on GitHub Actions and a short review before the next one starts.

| Phase | Builds | Done when |
|---|---|---|
| 1 (built) | Module skeleton, `InstallerRules.psd1`, `Get-SWInstallerInfo`, CI | Detection works for all five types. Unit tests use small test files generated during the test run. A separate CI job downloads a few real installers (pinned URLs and hashes, not committed) and checks they are detected correctly. CI runs on Windows PowerShell 5.1 and PowerShell 7, plus PSScriptAnalyzer. |
| 2 (built) | `New-SWPackage` (PSADT v4) | Generated packages pass PSScriptAnalyzer and load PSADT without errors. |
| 3 (built; Sandbox run on a PC pending) | `Test-SWPackage` with the Sandbox and Local test hosts | The `.wsb` and harness are covered by unit tests; CI proves a real MSI and a real `.exe` end to end with the Local host; one manual Sandbox run on a Windows PC. |
| 4 (built) | `New-SWIntuneWin`, `Export-SWReport` | Pinned download, hash and signature checks tested (including a tampered file being refused). Report and `intune.json` match the test result. |
| 5 (built; tag after the PC check) | `Invoke-Silentwrap`, docs, v0.1.0 | The README walk-through works from a clean Windows PC. |

### Notes from building Phase 2

- The script is filled in with the PowerShell parser, not text search: only the `$adtSession` values and the three `## <Perform ... tasks here>` places change. If the PSADT template changes shape, Silentwrap stops with an error instead of writing a broken script.
- MSI installs use PSADT's own silent MSI switches (`REBOOT=ReallySuppress /QN` in its config) and add `ALLUSERS=1` when the MSI may install per user. Uninstall uses the ProductCode.
- EXE uninstall finds the app by its exact name in Add or Remove Programs. Until Phase 3 confirms that name in the Sandbox, it comes from the installer's version info.
- Values read from an installer are untrusted. They are always written as single-quoted string literals, with every kind of quote doubled and control characters removed. Tests check that hostile names stay text.
- PSADT's template is signed. Silentwrap removes the signature block from the edited script, because it would no longer be valid, and says so in the result.

### Notes from building Phase 3

- The harness (`Silentwrap/Harness/Invoke-SWHarness.ps1`) is one self-contained file for Windows PowerShell 5.1, because Windows Sandbox has no PowerShell 7. It copies the package to a local folder (as Intune does), so the read-only mapping is never written to.
- Detection rules: MSI uses the ProductCode. EXE uses a registry rule on the uninstall entry the install created: `DisplayVersion` greater than or equal to the version seen, or "key exists" when the version is not a number. Hidden entries (`SystemComponent = 1`, such as the MSIs inside a Burn bundle) are skipped. An install that only registers under HKCU is reported as a per-user install.
- When an EXE registers under another name than expected, the `-Name` in the script is corrected with the parser and the whole test runs again. On the Local host the leftover app is first removed with the corrected script, so the second run starts clean.
- The harness always writes `result.json`, even when it fails, and refuses to test when the app is already installed, because that would prove nothing.
- The Local test host runs only with `SILENTWRAP_DISPOSABLE_MACHINE=1` and as an administrator. The generic `CI` variable is not enough, because self-hosted runners are not disposable.

### Notes from building Phase 4

- IntuneWinAppUtil 1.8.7 is pinned by tag, commit and SHA256. Microsoft keeps the `.exe` in the repository rather than as a release asset, so it is downloaded from the commit, which cannot move. Its hash and Authenticode signature (valid, organisation "Microsoft Corporation") are checked before every use, not only after download.
- `Test-SWPackage` saves a hash of the Package folder. `New-SWIntuneWin` refuses to build when the last test failed or the folder has changed since, so the `.intunewin` is always the package that was proven.
- `intune.json` uses the property names of Microsoft Graph's `win32LobApp`, so a later upload step can send it as it is. Architecture is `x64` only, because the test ran on 64-bit Windows; the minimum OS is left to the admin.
- `report.md` is written for every package, passed or failed, for change requests. Values from the installer are escaped (backslash escapes in text, no backticks in code spans).

### Notes from building Phase 5

- `Invoke-Silentwrap` runs the five steps and always writes the report. It stops at an Unknown installer and builds no `.intunewin` when the test fails.
- The Intune version and publisher are the values the app registered in Add or Remove Programs during the test, which can differ from the installer's own metadata (Notepad++ "8.991" vs 8.9.9.1). The report shows both when they differ.
- The end-to-end CI job now runs `Invoke-Silentwrap` itself, so CI runs the command the README tells people to use.
- Release check still open: one run with the Windows Sandbox test host on a physical Windows PC, then tag v0.1.0.

## Testing and CI

- Pester 5 tests in `tests/`, one file per command.
- GitHub Actions on `windows-latest`: one job in Windows PowerShell 5.1, one in PowerShell 7, one running PSScriptAnalyzer with the repo's settings file.
- Tests that need Windows APIs (MSI COM, Authenticode) are tagged so they skip on macOS and Linux.

## After the MVP

In this order unless we decide otherwise:

1. WPF GUI that calls the same commands
2. AI suggestions (Decision 3)
3. Recipes: save the answers for an app so the next version can be packaged in one step
4. `wsb.exe` test host for Windows 11 24H2 and later
5. Optional upload to Intune through Microsoft Graph
