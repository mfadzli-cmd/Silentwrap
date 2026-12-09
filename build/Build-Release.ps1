<#
.SYNOPSIS
Builds the release files: the module ZIP, its SHA256 and the release notes.

.DESCRIPTION
Copies the Silentwrap module folder and the licence to out/release/Silentwrap,
which is also the folder that Publish-Module publishes. Then it writes:

  out/Silentwrap-<version>.zip         the module folder, for a manual install
  out/Silentwrap-<version>.zip.sha256  its SHA256
  out/release-notes.md                 the CHANGELOG section for the version

It stops when the manifest is invalid, when -Version does not match the
manifest's ModuleVersion, or when CHANGELOG.md has no section for the version.

.PARAMETER Version
The version being released, for example from the tag v0.1.0. Defaults to
the manifest's ModuleVersion.

.PARAMETER OutputPath
Where to write the files. Defaults to out/ in the repository.

.EXAMPLE
./build/Build-Release.ps1 -Version 0.1.0
#>
[CmdletBinding()]
param(
    [string]$Version,

    [string]$OutputPath
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Path $PSScriptRoot -Parent
if (-not $OutputPath) {
    $OutputPath = Join-Path $root 'out'
}
$manifestPath = Join-Path $root 'Silentwrap/Silentwrap.psd1'
$manifest = Test-ModuleManifest -Path $manifestPath
$moduleVersion = $manifest.Version.ToString()
if (-not $Version) {
    $Version = $moduleVersion
}
$Version = $Version.TrimStart('v')
if ($Version -ne $moduleVersion) {
    throw "The release version $Version does not match ModuleVersion $moduleVersion in Silentwrap.psd1. Update the manifest first."
}

# The CHANGELOG section for this version, up to the next '## ' heading.
$changelog = Get-Content -LiteralPath (Join-Path $root 'CHANGELOG.md')
$start = -1
for ($i = 0; $i -lt $changelog.Count; $i++) {
    if ($changelog[$i] -match ('^## {0}(\s|$)' -f [regex]::Escape($Version))) {
        $start = $i
        break
    }
}
if ($start -lt 0) {
    throw "CHANGELOG.md has no '## $Version' section."
}
if ($changelog[$start] -match 'not yet tagged') {
    throw "The CHANGELOG.md section for $Version still says 'not yet tagged'. Put the release date in its heading first."
}
$notes = New-Object -TypeName System.Collections.Generic.List[string]
for ($i = $start + 1; $i -lt $changelog.Count; $i++) {
    if ($changelog[$i] -match '^## ') {
        break
    }
    $notes.Add($changelog[$i])
}

$staging = Join-Path $OutputPath 'release'
if (Test-Path -LiteralPath $staging) {
    Remove-Item -LiteralPath $staging -Recurse -Force
}
$moduleFolder = Join-Path $staging 'Silentwrap'
New-Item -ItemType Directory -Path $staging -Force | Out-Null
Copy-Item -LiteralPath (Join-Path $root 'Silentwrap') -Destination $staging -Recurse
Copy-Item -LiteralPath (Join-Path $root 'LICENSE') -Destination $moduleFolder

$zipPath = Join-Path $OutputPath ('Silentwrap-{0}.zip' -f $Version)
if (Test-Path -LiteralPath $zipPath) {
    Remove-Item -LiteralPath $zipPath -Force
}
Compress-Archive -Path $moduleFolder -DestinationPath $zipPath
$hash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash
$hashPath = $zipPath + '.sha256'
[System.IO.File]::WriteAllText($hashPath, ('{0}  {1}' -f $hash, (Split-Path -Path $zipPath -Leaf)) + "`n")

$notesPath = Join-Path $OutputPath 'release-notes.md'
$notesText = (($notes -join "`n").Trim()) + "`n`nSHA256 of ``$(Split-Path -Path $zipPath -Leaf)``: ``$hash```n"
[System.IO.File]::WriteAllText($notesPath, $notesText)

[pscustomobject]@{
    Version      = $Version
    ModulePath   = $moduleFolder
    ZipPath      = $zipPath
    Sha256       = $hash
    HashPath     = $hashPath
    NotesPath    = $notesPath
}
