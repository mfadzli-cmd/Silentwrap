<#
.SYNOPSIS
Runs PSScriptAnalyzer on the module and build scripts.

.DESCRIPTION
Uses the repo's PSScriptAnalyzerSettings.psd1. Fails when any rule reports
an error or warning.

.EXAMPLE
./build/Invoke-Analyzer.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$root = Split-Path -Path $PSScriptRoot -Parent
$dependencies = Import-PowerShellDataFile -LiteralPath (Join-Path $PSScriptRoot 'Dependencies.psd1')

& (Join-Path $PSScriptRoot 'Install-Dependencies.ps1') -Name 'PSScriptAnalyzer'
Import-Module -Name PSScriptAnalyzer -RequiredVersion $dependencies.PSScriptAnalyzer

$settings = Join-Path $root 'PSScriptAnalyzerSettings.psd1'
$findings = @(
    foreach ($folder in @('Silentwrap', 'build')) {
        Invoke-ScriptAnalyzer -Path (Join-Path $root $folder) -Recurse -Settings $settings
    }
)

if ($findings.Count -gt 0) {
    $findings | Format-Table -Property Severity, RuleName, ScriptName, Line, Message -AutoSize -Wrap | Out-String -Width 200 | Write-Information -InformationAction Continue
    throw "PSScriptAnalyzer found $($findings.Count) issue(s)."
}
Write-Information -MessageData 'PSScriptAnalyzer found no issues.' -InformationAction Continue
