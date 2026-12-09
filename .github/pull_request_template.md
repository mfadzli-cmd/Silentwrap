## What this changes

<!-- One change per pull request. Link the issue it fixes, if any. -->

## How it was tested

- [ ] Unit tests (`./build/Invoke-Tests.ps1`)
- [ ] PSScriptAnalyzer (`./build/Invoke-Analyzer.ps1`)
- [ ] Integration tests (`./build/Invoke-Tests.ps1 -Tag Integration`), if detection, packaging or IntuneWinAppUtil changed
- [ ] `Invoke-Silentwrap` in Windows Sandbox on a real installer, if the test harness or generated script changed (Windows build: )

## Checklist

- [ ] Works in Windows PowerShell 5.1 and PowerShell 7
- [ ] New installer rules link to the vendor's documentation for every switch
- [ ] `CHANGELOG.md` updated for anything a user would notice
