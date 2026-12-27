<#
.SYNOPSIS
Downloads Microsoft's IntuneWinAppUtil.exe before a test needs it.

.DESCRIPTION
For the tests that make a real package. GitHub's file server sometimes answers
503 for a moment, and this asks again. The module still checks the file's
SHA256 and signature before it uses it.

.PARAMETER SilentwrapHome
The folder that SILENTWRAP_HOME points to in the test.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$SilentwrapHome
)

$pin = (Import-PowerShellDataFile -LiteralPath (Join-Path $PSScriptRoot '../Silentwrap/Data/Dependencies.psd1')).IntuneWinAppUtil
$folder = Join-Path $SilentwrapHome "Tools/IntuneWinAppUtil/$($pin.Version)"
New-Item -ItemType Directory -Path $folder -Force | Out-Null
# curl.exe comes with Windows, and only its retry works in Windows PowerShell 5.1 too.
& curl.exe --silent --show-error --fail --location --retry 6 --retry-delay 10 --output (Join-Path $folder 'IntuneWinAppUtil.exe') $pin.Url
if ($LASTEXITCODE -ne 0) { throw "IntuneWinAppUtil.exe couldn't be downloaded (curl exit code $LASTEXITCODE)." }
