<#
.SYNOPSIS
Proves build/Update-Catalog.ps1: from a catalog with old versions, it has to
find its way back to the real one.

.DESCRIPTION
Needs Windows, to read .msi files. Downloads every app's installer.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$update = Join-Path $PSScriptRoot 'Update-Catalog.ps1'
$real = Join-Path $PSScriptRoot '../catalog/catalog.json'
$work = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
$old = Join-Path $work 'catalog.json'
$updates = Join-Path $work 'updates.json'

$expected = (Get-Content -LiteralPath $real -Raw | ConvertFrom-Json).apps
(Get-Content -LiteralPath $real -Raw) -replace '("version": ")[^"]*', '${1}0.1' -replace '("sha256": ")[^"]*', "`${1}$('0' * 64)" |
    Set-Content -LiteralPath $old -NoNewline
$before = Get-Content -LiteralPath $old -Raw

& $update -Catalog $old -Updates $updates
$actual = (Get-Content -LiteralPath $old -Raw | ConvertFrom-Json).apps

$failed = $false
foreach ($app in $expected) {
    $now = $actual | Where-Object { $_.id -eq $app.id }
    if ($now.version -eq '0.1') {
        # The vendor and winget can disagree for a while after a release.
        Write-Output "::warning::$($app.name) was not tested: no version was found."
        if (-not $app.installer.PSObject.Properties['newest_only']) { $failed = $true }
        continue
    }
    if ([version]$now.version -gt [version]$app.version) {
        Write-Output "  ok  $($app.name) $($now.version) is newer than the catalog's $($app.version)"
        continue
    }
    $now.tested = $app.tested
    if ((ConvertTo-Json $now -Depth 9) -ceq (ConvertTo-Json $app -Depth 9)) { Write-Output "  ok  $($app.name) $($now.version)" }
    else {
        Write-Output "FAILED: $($app.name) came back different:" (ConvertTo-Json $now -Depth 9)
        $failed = $true
    }
}

# Only the apps that passed their test may go in.
Set-Content -LiteralPath $old -Value $before -NoNewline
& $update -Catalog $old -Updates $updates -Apply -Id 'putty'
$changed = (Get-Content -LiteralPath $old -Raw | ConvertFrom-Json).apps | Where-Object { $_.version -ne '0.1' }
if (@($changed).Count -eq 1 -and $changed.id -eq 'putty') { Write-Output '  ok  only the app that passed is updated' }
else { Write-Output "FAILED: updated $($changed.id -join ', ')"; $failed = $true }

Remove-Item -LiteralPath $work -Recurse -Force
if ($failed) { throw 'The catalog update has a problem.' }
