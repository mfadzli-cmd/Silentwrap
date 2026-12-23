# How Silentwrap works

## 1. Identify the installer

Silentwrap reads the file's headers and searches it for markers of each installer type. It doesn't run the installer to find out. The result lists every marker it found and where, with a confidence level.

| Type | Recognised by | Silent install | Silent uninstall |
|---|---|---|---|
| MSI | Compound file header, Property table | PSADT's `REBOOT=ReallySuppress /QN` | by ProductCode |
| WiX Burn | `.wixburn` PE section | `/quiet /norestart` | `/uninstall /quiet /norestart` |
| NSIS | NSIS header signature | `/S` | `/S` (and waits for the uninstaller's hand-off) |
| Inno Setup | Setup data header, loader table | `/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP-` | `/VERYSILENT /SUPPRESSMSGBOXES /NORESTART` |
| 7-Zip | 7-Zip installer version info | `/S` | `/S` (and waits for the uninstaller's hand-off) |
| InstallShield | InstallShield markers | `/s /v"/qn REBOOT=ReallySuppress"` (Basic MSI) | from the uninstall registry entry |

Each switch comes from the vendor's documentation, which [the rules file](../Silentwrap/Data/InstallerRules.psd1) links to. An installer that matches none of these is reported as **Unknown**, and Silentwrap stops. It doesn't guess, but you can [give the switches yourself](powershell.md#an-installer-silentwrap-doesnt-recognise).

## 2. Generate the package

Silentwrap creates the package with PSAppDeployToolkit's own `New-ADTTemplate`. It then changes only the `$adtSession` values and the install, uninstall and repair sections of `Invoke-AppDeployToolkit.ps1`, using the PowerShell parser rather than text search. Product names, publishers and file names from the installer are always written as quoted text, so a hostile name can't inject code.

## 3. Prove it in Windows Sandbox

Silentwrap starts a Sandbox with networking, clipboard and printer sharing turned off. The package is mapped read-only. A test script inside the Sandbox:

1. records the uninstall entries in the registry
2. installs with the same command Intune uses: `Invoke-AppDeployToolkit.exe -DeploymentType Install -DeployMode Silent`
3. finds the entry the install added, and makes the detection rule from it (for an MSI, the ProductCode)
4. checks that the rule finds the app
5. uninstalls the same way
6. checks that the rule no longer finds it, and lists anything still left in Add or Remove Programs

If the app registered under a different name than expected (common for `.exe` installers), the test corrects the uninstall step in its copy of the package before step 5. Silentwrap then makes the same change to your package and checks that it is byte for byte the script that ran. If it isn't, Silentwrap runs the whole test again, so the result always belongs to the final script.

## 4. Build only what passed

`Test-SWPackage` saves a hash of the package. `New-SWIntuneWin` refuses to build when the last test failed or the package has changed since. Microsoft's `IntuneWinAppUtil.exe` is downloaded at a pinned version and checked before every use.

## 5. Report

`report.md` covers:

- the result, exit codes and timings
- both detection checks
- the detection rule in plain words
- the Intune settings
- the evidence for the installer type
- the generated code and the log files

`intune.json` holds the same Intune settings with the property names of Microsoft Graph's `win32LobApp`. Silentwrap uploads nothing.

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

## Trust and safety

- **Nothing third-party is bundled or committed.**
  - PSAppDeployToolkit 4.1.8 is saved from the PowerShell Gallery and checked for its version and GUID.
  - IntuneWinAppUtil 1.8.7 is downloaded from [Microsoft's repository](https://github.com/microsoft/Microsoft-Win32-Content-Prep-Tool) at a fixed commit. Its SHA256 and its Authenticode signature (valid, from Microsoft Corporation) are checked before every use.
- **Installer metadata is treated as untrusted.** It is quoted in scripts and escaped in reports, and tests check hostile names.
- **The installer never runs on your PC.** Only the disposable Sandbox runs it, with networking off unless you pass `-AllowNetwork`.
- **The `Local` test host is for throwaway machines only.** It installs on the machine itself, so it runs only where `SILENTWRAP_DISPOSABLE_MACHINE=1` is set, and only as an administrator. GitHub's runners use it because they can't run Windows Sandbox.
- **AI assist is off unless you turn it on, and never trusted.** AI-suggested and AI-fixed switches pass safety checks and the Sandbox test before anything is built, AI gets at most 3 fix attempts per package, and the report shows what was sent to the provider.
- **The generated script is not signed.** Editing PSADT's signed template invalidates its signature, so Silentwrap removes the signature block and says so. Sign the script if your organisation requires it.
