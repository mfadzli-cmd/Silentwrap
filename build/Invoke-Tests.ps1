<#
.SYNOPSIS
Runs the Pester tests.

.DESCRIPTION
By default runs the unit tests. It leaves out the Integration tests, which
download real installers, and the EndToEnd tests, which install and
uninstall real apps on this machine (CI runners only). Results are written to TestResults/ in NUnit XML.

.PARAMETER Tag
Runs only tests with these tags, for example Integration.

.PARAMETER ExcludeTag
Leaves out tests with these tags. Defaults to Integration and EndToEnd.

.PARAMETER CI
Exits with a non-zero code when a test fails, for the CI pipeline.

.EXAMPLE
./build/Invoke-Tests.ps1

.EXAMPLE
./build/Invoke-Tests.ps1 -Tag Integration
#>
[CmdletBinding()]
param(
    [string[]]$Tag,

    [string[]]$ExcludeTag = @('Integration', 'EndToEnd'),

    [switch]$CI
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Path $PSScriptRoot -Parent
$dependencies = Import-PowerShellDataFile -LiteralPath (Join-Path $PSScriptRoot 'Dependencies.psd1')

& (Join-Path $PSScriptRoot 'Install-Dependencies.ps1') -Name 'Pester'
Remove-Module -Name Pester -ErrorAction SilentlyContinue
Import-Module -Name Pester -RequiredVersion $dependencies.Pester

if ($Tag) {
    $ExcludeTag = @($ExcludeTag | Where-Object { $_ -notin $Tag })
}

$edition = 'pwsh'
if ($PSVersionTable.PSEdition -eq 'Desktop') {
    $edition = 'powershell'
}
$resultsFolder = Join-Path $root 'TestResults'
New-Item -ItemType Directory -Path $resultsFolder -Force | Out-Null

$configuration = New-PesterConfiguration
$configuration.Run.Path = Join-Path $root 'tests'
$configuration.Run.PassThru = $true
$configuration.Output.Verbosity = 'Detailed'
$configuration.TestResult.Enabled = $true
$configuration.TestResult.OutputFormat = 'NUnitXml'
$configuration.TestResult.OutputPath = Join-Path $resultsFolder ('{0}-{1}.xml' -f $edition, ($(if ($Tag) { $Tag -join '-' } else { 'unit' })))
if ($Tag) {
    $configuration.Filter.Tag = $Tag
}
if ($ExcludeTag) {
    $configuration.Filter.ExcludeTag = $ExcludeTag
}

Write-Information -MessageData ('PowerShell {0} ({1}) on {2}' -f $PSVersionTable.PSVersion, $PSVersionTable.PSEdition, [System.Environment]::OSVersion.VersionString) -InformationAction Continue
$result = Invoke-Pester -Configuration $configuration

if ($CI -and ($result.FailedCount -gt 0 -or $result.Result -ne 'Passed')) {
    exit 1
}
