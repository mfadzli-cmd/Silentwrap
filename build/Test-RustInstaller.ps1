<#
.SYNOPSIS
Installs, opens, updates and uninstalls Silentwrap with its own installer.

.DESCRIPTION
It changes the current user's account, so it only runs where
SILENTWRAP_DISPOSABLE_MACHINE is 1.

.PARAMETER Setup
The SilentwrapSetup.exe to test.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$Setup
)

$ErrorActionPreference = 'Stop'
if ($env:SILENTWRAP_DISPOSABLE_MACHINE -ne '1') { throw 'This test only runs on a machine you can throw away.' }

$folder = Join-Path $env:LOCALAPPDATA 'Programs\Silentwrap'
$window = Join-Path $folder 'silentwrap-app.exe'
$command = Join-Path $folder 'silentwrap.exe'
$shortcut = Join-Path ([Environment]::GetFolderPath('Programs')) 'Silentwrap.lnk'
$uninstallKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\{6B1E3C0A-5D0F-4C27-9E0B-0C6C1E2B7A54}_is1'
$windowData = Join-Path $env:LOCALAPPDATA 'io.github.mfadzli-cmd.silentwrap'

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw "FAILED: $Message" }
    Write-Output "  ok  $Message"
}

function Invoke-Setup {
    param([string]$File, [string[]]$Arguments)
    $process = Start-Process -FilePath $File -ArgumentList $Arguments -PassThru
    $null = $process.Handle # Keeps the exit code readable.
    if (-not $process.WaitForExit(180000)) { throw "$File didn't finish in 3 minutes" }
    if ($process.ExitCode -ne 0 -and (Test-Path $log)) { Get-Content -LiteralPath $log -Tail 60 }
    Assert-True ($process.ExitCode -eq 0) "$(Split-Path $File -Leaf) ended with exit code $($process.ExitCode)"
}

function Open-Window {
    $process = Start-Process -FilePath $window -ArgumentList '--no-update' -PassThru
    foreach ($try in 1..60) {
        Start-Sleep -Seconds 1
        $process.Refresh()
        if ($process.HasExited) { throw "The window closed with exit code $($process.ExitCode)" }
        # WebView2 makes this folder when it starts.
        if ($process.MainWindowTitle -and (Test-Path -LiteralPath $windowData)) { break }
    }
    Assert-True ([bool]$process.MainWindowTitle) "the window opens after $try seconds: $($process.MainWindowTitle)"
}

$log = Join-Path ([System.IO.Path]::GetTempPath()) 'silentwrap-setup.log'
$silent = '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', "/LOG=`"$log`""
Invoke-Setup $Setup $silent
Assert-True ((Test-Path $window) -and (Test-Path $command) -and (Test-Path $shortcut)) 'the programs and the Start menu shortcut are there'
Assert-True ((New-Object -ComObject WScript.Shell).CreateShortcut($shortcut).TargetPath -eq $window) 'the shortcut opens the window'
$version = (Get-ItemProperty -LiteralPath $uninstallKey).DisplayVersion
Assert-True ((& $command --version) -eq "silentwrap $version") "Windows lists version $version, and so does the program"
Assert-True (@(& $command list --no-update).Count -ge 10) 'the command line lists the apps'

# A new PC doesn't have the Visual C++ runtime. GitHub's machines do, so look at what the programs ask for.
foreach ($program in $window, $command) {
    $text = [System.Text.Encoding]::ASCII.GetString([System.IO.File]::ReadAllBytes($program))
    Assert-True ($text -notmatch 'VCRUNTIME140\w*\.dll') "$(Split-Path $program -Leaf) doesn't need the Visual C++ runtime"
}

# The window is the hardest to close while it's still starting, so try that more than once.
foreach ($round in 1..5) {
    Open-Window
    Invoke-Setup $Setup $silent
    Assert-True (Test-Path $window) "installing over an open Silentwrap works, round $round"
    Get-Process -Name 'silentwrap-app' -ErrorAction Ignore | Stop-Process -Force
}
Open-Window
Get-Process -Name 'silentwrap-app' | Stop-Process -Force
Start-Sleep -Seconds 3

Invoke-Setup (Join-Path $folder 'unins000.exe') $silent
foreach ($try in 1..30) {
    if (-not (Test-Path $folder)) { break }
    Start-Sleep -Seconds 1
}
Assert-True (-not (Test-Path $folder) -and -not (Test-Path $shortcut) -and -not (Test-Path $uninstallKey)) 'uninstalling takes it off'
Assert-True (-not (Test-Path $windowData)) 'the window''s own files are gone too'
Write-Output 'The installer works.'
