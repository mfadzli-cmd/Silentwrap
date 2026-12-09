<#
.SYNOPSIS
Packages and proves the real test installers in Windows Sandbox, before a release.

.DESCRIPTION
GitHub's runners cannot run Windows Sandbox, so CI proves packages with the
Local test host only. Run this on a Windows PC with Windows Sandbox before
tagging a release, in Windows PowerShell 5.1 and in PowerShell 7.

For each installer in tests/Integration/RealInstallers.psd1 it:

1. downloads the installer and checks its pinned SHA256
2. checks that it is detected as the expected type
3. runs Invoke-Silentwrap with the Sandbox test host
4. records whether the test passed, how long it took, and whether the
   uninstall name was corrected

It stops first if Test-SWPrerequisite finds a problem. At the end it prints
a summary and writes it to summary.md in the output folder, for the release
pull request. It exits with code 1 when any installer fails.

The installers run only inside Windows Sandbox, never on this PC.

.PARAMETER OutputPath
Where the packages and the summary are written. Defaults to a
silentwrap-smoke folder in the temp folder.

.PARAMETER Name
Runs only the installers whose name matches one of these wildcards, for
example 'Notepad*'.

.PARAMETER ExamplesPath
Also copies report.md and intune.json of each passed package to a subfolder
of this folder, for docs/examples.

.EXAMPLE
./build/Invoke-SandboxSmokeTest.ps1

.EXAMPLE
./build/Invoke-SandboxSmokeTest.ps1 -Name 'WinMerge*' -ExamplesPath .\docs\examples
#>
[CmdletBinding()]
param(
    [string]$OutputPath = (Join-Path ([System.IO.Path]::GetTempPath()) 'silentwrap-smoke'),

    [string[]]$Name = @('*'),

    [string]$ExamplesPath
)

$ErrorActionPreference = 'Stop'

function Write-Line([string]$Text) {
    Write-Information -MessageData $Text -InformationAction Continue
}

$root = Split-Path -Path $PSScriptRoot -Parent
Import-Module (Join-Path $root 'Silentwrap/Silentwrap.psd1') -Force
. (Join-Path $root 'tests/Integration/IntegrationHelpers.ps1')

$problems = @(Test-SWPrerequisite | Where-Object { $_.Status -eq 'Fail' -or ($_.Check -eq 'Running Sandbox' -and $_.Status -ne 'Pass') })
if ($problems.Count -gt 0) {
    $problems | Format-List Check, Detail, Fix | Out-String | Write-Warning
    throw 'This PC cannot run the Sandbox test yet. Fix the problems above and run again.'
}

$list = (Import-PowerShellDataFile -LiteralPath (Join-Path $root 'tests/Integration/RealInstallers.psd1')).Installers
$selected = @($list | Where-Object {
        $installerName = $_.Name
        $_.ExpectedType -ne 'Unknown' -and @($Name | Where-Object { $installerName -like $_ }).Count -gt 0
    })
if ($selected.Count -eq 0) {
    throw "No installer in RealInstallers.psd1 matches: $($Name -join ', ')"
}
New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null

$results = New-Object -TypeName System.Collections.Generic.List[object]
foreach ($installer in $selected) {
    Write-Line ''
    Write-Line ('=== {0} ===' -f $installer.Name)
    $row = [ordered]@{
        Installer = $installer.Name
        Type      = $null
        Passed    = $false
        Corrected = $false
        Minutes   = $null
        Failures  = ''
    }
    $started = Get-Date
    try {
        $path = Get-TestInstaller -Installer $installer
        $info = Get-SWInstallerInfo -Path $path
        $row.Type = $info.InstallerType
        if ($info.InstallerType -ne $installer.ExpectedType) {
            throw "Detected as $($info.InstallerType), expected $($installer.ExpectedType)."
        }
        $run = Invoke-Silentwrap -Path $path -OutputPath $OutputPath -TestHost Sandbox -Force
        $row.Passed = [bool]$run.Passed
        $row.Corrected = [bool]($run.Test.CorrectedDuringTest -or $run.Test.Retested)
        $row.Failures = @($run.Failures) -join ' '
        if ($run.Passed -and $ExamplesPath) {
            $target = Join-Path $ExamplesPath (Split-Path -Path $run.PackageRoot -Leaf)
            New-Item -ItemType Directory -Path $target -Force | Out-Null
            Copy-Item -LiteralPath $run.ReportPath, $run.IntuneJsonPath -Destination $target -Force
        }
    }
    catch {
        $row.Failures = $_.Exception.Message
    }
    $row.Minutes = [math]::Round(((Get-Date) - $started).TotalMinutes, 1)
    $results.Add([pscustomobject]$row)
}

$commit = (& git -C $root rev-parse --short HEAD 2>$null)
$windows = [System.Environment]::OSVersion.Version.ToString()
$lines = New-Object -TypeName System.Collections.Generic.List[string]
$lines.Add('# Windows Sandbox smoke test')
$lines.Add('')
$lines.Add(('Silentwrap {0} (commit {1}), Windows {2}, {3} {4}, {5}.' -f (Get-Module Silentwrap).Version, $commit, $windows, $PSVersionTable.PSEdition, $PSVersionTable.PSVersion, (Get-Date).ToString('yyyy-MM-dd')))
$lines.Add('')
$lines.Add('| Installer | Type | Result | Uninstall name corrected | Minutes | Failures |')
$lines.Add('|---|---|---|---|---|---|')
foreach ($result in $results) {
    $outcome = 'Failed'
    if ($result.Passed) {
        $outcome = 'Passed'
    }
    $lines.Add(('| {0} | {1} | {2} | {3} | {4} | {5} |' -f $result.Installer, $result.Type, $outcome, $result.Corrected, $result.Minutes, ($result.Failures -replace '\|', '\|')))
}
$summaryPath = Join-Path $OutputPath 'summary.md'
[System.IO.File]::WriteAllText($summaryPath, ($lines -join "`n") + "`n")

Write-Line ''
Write-Line ($results | Format-Table -AutoSize Installer, Type, Passed, Corrected, Minutes | Out-String)
Write-Line "Summary: $summaryPath"
$failed = @($results | Where-Object { -not $_.Passed })
if ($failed.Count -gt 0) {
    Write-Line ('{0} of {1} failed.' -f $failed.Count, $results.Count)
    exit 1
}
Write-Line ('All {0} passed.' -f $results.Count)
