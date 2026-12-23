# Shared by the integration tests. Downloads the pinned real installers once
# per run and checks their SHA256 before they are used.

$script:TestInstallerCache = $env:SILENTWRAP_TEST_CACHE
if (-not $script:TestInstallerCache) {
    $script:TestInstallerCache = Join-Path ([System.IO.Path]::GetTempPath()) 'silentwrap-real-installers'
}
New-Item -ItemType Directory -Path $script:TestInstallerCache -Force | Out-Null

function Get-TestInstaller {
    param(
        [Parameter(Mandatory)]
        [hashtable]$Installer
    )

    $name = [System.IO.Path]::GetFileName(([uri]$Installer.Url).AbsolutePath)
    $path = Join-Path $script:TestInstallerCache $name
    if (Test-Path -LiteralPath $path) {
        if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -eq $Installer.Sha256) {
            return $path
        }
        Remove-Item -LiteralPath $path -Force
    }

    $previousProgress = $ProgressPreference
    $ProgressPreference = 'SilentlyContinue'
    try {
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
        # A dropped connection is not a test failure, so try three times.
        foreach ($attempt in 1..3) {
            try {
                Invoke-WebRequest -Uri $Installer.Url -OutFile $path -UseBasicParsing
                break
            }
            catch {
                if ($attempt -eq 3) {
                    throw
                }
                Start-Sleep -Seconds (5 * $attempt)
            }
        }
    }
    finally {
        $ProgressPreference = $previousProgress
    }

    $hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
    if ($hash -ne $Installer.Sha256) {
        Remove-Item -LiteralPath $path -Force
        throw "The download of $($Installer.Url) has SHA256 $hash, but $($Installer.Sha256) is pinned. The file was deleted."
    }
    return $path
}
