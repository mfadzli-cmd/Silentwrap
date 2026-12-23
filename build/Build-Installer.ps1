<#
.SYNOPSIS
Builds SilentwrapSetup.exe, the installer for people who don't use PowerShell.

.DESCRIPTION
Compiles build/installer/Silentwrap.iss with Inno Setup 6 and writes:

  out/SilentwrapSetup.exe         the installer
  out/SilentwrapSetup.exe.sha256  its SHA256

The file name has no version, so releases/latest/download/SilentwrapSetup.exe
always gives the newest one. The version comes from the module manifest.

Needs Windows with Inno Setup 6 (GitHub's Windows runners have it). The
installer is not signed.

.PARAMETER OutputPath
Where to write the files. Defaults to out/ in the repository.

.EXAMPLE
./build/Build-Installer.ps1
#>
[CmdletBinding()]
param(
    [string]$OutputPath
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Path $PSScriptRoot -Parent
if (-not $OutputPath) {
    $OutputPath = Join-Path $root 'out'
}
$version = (Import-PowerShellDataFile -LiteralPath (Join-Path $root 'Silentwrap/Silentwrap.psd1')).ModuleVersion

$candidates = @(
    (Get-Command -Name 'ISCC.exe' -ErrorAction SilentlyContinue | ForEach-Object { $_.Source })
    (Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 6\ISCC.exe')
    (Join-Path $env:LOCALAPPDATA 'Programs\Inno Setup 6\ISCC.exe')
) | Where-Object { $_ -and (Test-Path -LiteralPath $_) }
$compiler = @($candidates)[0]
if (-not $compiler) {
    throw 'Inno Setup 6 was not found. Install it from https://jrsoftware.org/isinfo.php (or: winget install JRSoftware.InnoSetup) and run again.'
}

New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null
$OutputPath = (Resolve-Path -LiteralPath $OutputPath).Path
& $compiler '/Qp' "/DAppVersion=$version" "/O$OutputPath" (Join-Path $PSScriptRoot 'installer\Silentwrap.iss') | Write-Verbose
if ($LASTEXITCODE -ne 0) {
    throw "Inno Setup ended with exit code $LASTEXITCODE. Run with -Verbose to see its output."
}

$setupPath = Join-Path $OutputPath 'SilentwrapSetup.exe'
$hash = (Get-FileHash -LiteralPath $setupPath -Algorithm SHA256).Hash
$hashPath = $setupPath + '.sha256'
[System.IO.File]::WriteAllText($hashPath, ('{0}  SilentwrapSetup.exe' -f $hash) + "`n")

[pscustomobject]@{
    Version   = $version
    SetupPath = $setupPath
    Sha256    = $hash
    HashPath  = $hashPath
}
