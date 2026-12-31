# Working on the PowerShell version

The [PowerShell version](powershell-version.md) gets fixes, but no new features.

## Set up

You need PowerShell 7 or Windows PowerShell 5.1, and Git. Windows is needed to create and test packages, but most unit tests also run in PowerShell 7 on macOS and Linux.

```powershell
git clone https://github.com/mfadzli-cmd/Silentwrap.git
cd Silentwrap
./build/Invoke-Tests.ps1        # installs the pinned Pester version on first run
./build/Invoke-Analyzer.ps1     # PSScriptAnalyzer with the repository settings
```

Integration tests download real installers and use the real PSAppDeployToolkit and IntuneWinAppUtil:

```powershell
./build/Invoke-Tests.ps1 -Tag Integration
```

The end-to-end tests install and uninstall real apps **on the machine they run on**. They only run where `SILENTWRAP_DISPOSABLE_MACHINE=1` is set, such as GitHub's runners. Don't set it on your own PC. To try a change end to end on your PC, use `Invoke-Silentwrap` with the default Windows Sandbox test host.

## Rules for code

- **Windows PowerShell 5.1 and PowerShell 7.** No `??`, ternary operators, `ForEach-Object -Parallel` or other 7-only syntax. PSScriptAnalyzer checks the syntax for both.
- **ASCII only** in `.ps1`, `.psm1` and `.psd1` files, because Windows PowerShell 5.1 misreads UTF-8 without a byte order mark. A test checks this.
- **Installer metadata is untrusted.** Anything read from an installer (names, versions, file names) goes into generated scripts only through `ConvertTo-SWPSLiteral`, and into reports through the Markdown escaping in `ConvertTo-SWReportMarkdown`. Add a test with a hostile value when you add a new place that writes one.
- **Every public command has full comment-based help**, with a description of every parameter and at least one example. A test checks this.
- **Tests come with the change.** Unit tests mock the test host and PSADT; see `tests/TestHelpers.ps1` for the fixtures.

## Adding an installer type

Installer types live in [`Silentwrap/Data/InstallerRules.psd1`](../Silentwrap/Data/InstallerRules.psd1). A new type needs:

1. **Markers** that identify it from the file alone: a file header, a PE section name, or bytes in the file. Prefer something the vendor's tooling always writes, such as a section name or version-info string, and give it `High` confidence only when it can't appear in other installers.
2. **Silent switches from the vendor's documentation**, with the link in `Documentation`. Silentwrap doesn't ship switches that only "usually work". If the switches are only documented in source code, link it in `Notes`.
3. **`UninstallWaitsForChildProcesses = $true`** if the uninstaller starts a copy of itself and exits (NSIS and 7-Zip do).
4. **A fixture** in `New-SWTestInstaller` (`tests/TestHelpers.ps1`) that carries the markers, and a case in `tests/Get-SWInstallerInfo.Tests.ps1`.
5. **A real installer** in `tests/Integration/RealInstallers.psd1` if there is a stable public download, with its SHA256.
6. **Proof.** Run `Invoke-Silentwrap` on a real installer in Windows Sandbox and attach the `report.md` to the pull request.

Order matters: when markers of several types are found, the highest confidence wins and ties go to the type listed first, which is why bundle formats come before the formats they contain.
