# Contributing to Silentwrap

Thanks for helping. Silentwrap's promise is that every package it builds has been proven by a real install and uninstall, so contributions are judged by one question first: does this keep the proof honest?

## Ways to help

- **Report an installer Silentwrap doesn't recognise.** Use the [installer not recognised](https://github.com/mfadzli-cmd/Silentwrap/issues/new?template=installer-not-recognised.yml) template. A public download link and the vendor's page about silent switches are the most useful things you can include.
- **Report a bug.** Use the [bug report](https://github.com/mfadzli-cmd/Silentwrap/issues/new?template=bug-report.yml) template, and attach the `report.md` and `silentwrap.json` from the package folder when you can.
- **Add an installer type** (see below).
- **Improve the docs.** If something confused you, it will confuse the next person too.

For a security problem, follow [SECURITY.md](SECURITY.md) and don't open a public issue.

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

Installer types live in [`Silentwrap/Data/InstallerRules.psd1`](Silentwrap/Data/InstallerRules.psd1). A new type needs:

1. **Markers** that identify it from the file alone: a file header, a PE section name, or bytes in the file. Prefer something the vendor's tooling always writes, such as a section name or version-info string, and give it `High` confidence only when it can't appear in other installers.
2. **Silent switches from the vendor's documentation**, with the link in `Documentation`. Silentwrap doesn't ship switches that only "usually work". If the switches are only documented in source code, link it in `Notes`.
3. **`UninstallWaitsForChildProcesses = $true`** if the uninstaller starts a copy of itself and exits (NSIS and 7-Zip do).
4. **A fixture** in `New-SWTestInstaller` (`tests/TestHelpers.ps1`) that carries the markers, and a case in `tests/Get-SWInstallerInfo.Tests.ps1`.
5. **A real installer** in `tests/Integration/RealInstallers.psd1` if there is a stable public download, with its SHA256.
6. **Proof.** Run `Invoke-Silentwrap` on a real installer in Windows Sandbox and attach the `report.md` to the pull request.

Order matters: when markers of several types are found, the highest confidence wins and ties go to the type listed first, which is why bundle formats come before the formats they contain.

## Pull requests

- Keep each pull request to one change, and describe what you tested (unit, integration, Sandbox on which Windows build).
- CI runs the unit, integration and end-to-end tests in Windows PowerShell 5.1 and PowerShell 7, plus PSScriptAnalyzer. All must pass.
- Add a line to the `CHANGELOG.md` section at the top for anything a user would notice.

## Releasing

For maintainers:

1. On a Windows PC with Windows Sandbox, run `./build/Invoke-SandboxSmokeTest.ps1` in Windows PowerShell 5.1 and in PowerShell 7. Every installer must pass. Keep the `summary.md` it writes.
2. Set `ModuleVersion` in `Silentwrap/Silentwrap.psd1`, and change the version's `CHANGELOG.md` heading from "(not yet tagged)" to the release date, for example `## 0.1.0 (2026-12-09)`. Merge that to `main`.
3. Tag the merge commit `v<version>` and push the tag. The Release workflow runs the unit tests and PSScriptAnalyzer, builds the ZIP with `./build/Build-Release.ps1`, creates the GitHub release with the CHANGELOG section as its notes, and publishes the module to the PowerShell Gallery when the `PSGALLERY_API_KEY` secret is set.

`./build/Build-Release.ps1` also runs locally, to check the release files before tagging.

By contributing, you agree that your contribution is licensed under the [MIT licence](LICENSE).
