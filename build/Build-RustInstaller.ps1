<#
.SYNOPSIS
Builds SilentwrapSetup.exe, the installer for the Rust version.

.DESCRIPTION
Builds the window and the command line, then compiles crates/app/installer.iss
with Inno Setup 6. Writes:

  out/SilentwrapSetup.exe         the installer
  out/SilentwrapSetup.exe.sha256  its SHA256

Needs Windows with Rust and Inno Setup 6. GitHub's Windows runners have both.
The installer is not signed.

.PARAMETER OutputPath
Where to write the files. Defaults to out/ in the repository.

.EXAMPLE
./build/Build-RustInstaller.ps1
#>
[CmdletBinding()]
param(
    [string]$OutputPath
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Path $PSScriptRoot -Parent
if (-not $OutputPath) { $OutputPath = Join-Path $root 'out' }

$compiler = @(
    (Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 6\ISCC.exe')
    (Join-Path $env:LOCALAPPDATA 'Programs\Inno Setup 6\ISCC.exe')
) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $compiler) {
    throw 'Inno Setup 6 was not found. Install it with: winget install JRSoftware.InnoSetup'
}

Push-Location $root
try {
    cargo build --release --locked --package silentwrap-cli
    if ($LASTEXITCODE -ne 0) { throw 'The command line could not be built.' }
    # The feature puts the pages inside the program.
    cargo build --release --locked --package silentwrap-app --features tauri/custom-protocol
    if ($LASTEXITCODE -ne 0) { throw 'The window could not be built.' }
    $metadata = cargo metadata --format-version 1 --no-deps --locked | ConvertFrom-Json
}
finally { Pop-Location }

$version = ($metadata.packages | Where-Object name -EQ 'silentwrap-app').version
$programs = Join-Path $metadata.target_directory 'release'
New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null
$OutputPath = (Resolve-Path -LiteralPath $OutputPath).Path
$settings = @(
    '/Qp'
    "/DAppVersion=$version"
    "/DNumericVersion=$(($version -split '-')[0])"
    "/DPrograms=$programs"
    "/O$OutputPath"
)
& $compiler @settings (Join-Path $root 'crates\app\installer.iss') | Out-Host
if ($LASTEXITCODE -ne 0) { throw "Inno Setup ended with exit code $LASTEXITCODE." }

$setup = Join-Path $OutputPath 'SilentwrapSetup.exe'
$hash = (Get-FileHash -LiteralPath $setup -Algorithm SHA256).Hash
[System.IO.File]::WriteAllText("$setup.sha256", "$hash  SilentwrapSetup.exe`n")
[pscustomobject]@{ Version = $version; SetupPath = $setup; Sha256 = $hash }
