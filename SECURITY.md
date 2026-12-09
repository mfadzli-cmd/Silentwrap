# Security policy

Silentwrap runs installers, downloads tools and writes scripts that run as SYSTEM on managed devices, so security reports are taken seriously.

## Reporting a vulnerability

Please **don't open a public issue**. Report it privately through GitHub: on the repository's **Security** tab, choose **Report a vulnerability**. You'll get a reply within 7 days.

Useful details:

- the Silentwrap version or commit
- what an attacker controls (for example the installer file, its metadata, or the output folder)
- steps or a file that shows the problem

## Supported versions

Fixes go into the latest release only, while Silentwrap is before version 1.0.

## What is in scope

- Code injection into the generated `Invoke-AppDeployToolkit.ps1`, `report.md`, `intune.json` or `.wsb` file through installer metadata or file names
- A way for the installer under test to escape or affect the host through the Sandbox configuration Silentwrap writes (mapped folders, networking, logon command)
- Silentwrap running an installer on the host instead of in the Sandbox, or the `Local` test host running without its safeguards
- Bypassing the version, hash or signature checks on PSAppDeployToolkit or IntuneWinAppUtil
- Building a `.intunewin` from a package that didn't pass its test or changed after it

## Out of scope

- Vulnerabilities in Windows Sandbox, PSAppDeployToolkit or IntuneWinAppUtil themselves. Report those to Microsoft or the PSAppDeployToolkit project.
- What an installer does inside the Sandbox. Silentwrap runs untrusted installers by design; the Sandbox is the boundary.
- The `Local` test host doing what it says on a machine marked as disposable.

## How Silentwrap limits risk

See [Trust and safety](README.md#trust-and-safety) in the README.
