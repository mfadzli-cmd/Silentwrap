<#
.SYNOPSIS
Writes the changelog's part about the version in Cargo.toml to a file.

.DESCRIPTION
Stops when that version isn't ready to release: a development version, or
one without a date in CHANGELOG.md.

.PARAMETER OutputPath
The file to write.

.EXAMPLE
./build/Get-RustReleaseNote.ps1 -OutputPath notes.md
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$OutputPath
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Path $PSScriptRoot -Parent
$cargo = Get-Content -LiteralPath (Join-Path $root 'Cargo.toml') -Raw
$version = [regex]::Match($cargo, '(?m)^version = "([^"]+)"').Groups[1].Value
if ($version -notmatch '^\d+\.\d+\.\d+$') { throw "Version '$version' in Cargo.toml isn't one to release." }

$changelog = (Get-Content -LiteralPath (Join-Path $root 'CHANGELOG.md') -Raw) -replace "`r"
$heading = '(?m)^## {0} \(\d{{4}}-\d\d-\d\d\)\n' -f [regex]::Escape($version)
$found = [regex]::Match($changelog, $heading + '([\s\S]*?)(?=^## |\z)')
if (-not $found.Success) { throw "CHANGELOG.md has no heading '## $version (year-month-day)'." }
Set-Content -LiteralPath $OutputPath -Value $found.Groups[1].Value.Trim()
