<#
.SYNOPSIS
Installs the pinned test modules (Pester, PSScriptAnalyzer) for the current user.

.DESCRIPTION
Windows PowerShell 5.1 ships with Pester 3.4, which is signed by a different
publisher than current Pester releases, so -SkipPublisherCheck is needed to
install the pinned version next to it.

.PARAMETER Name
The modules to install. Defaults to all modules in Dependencies.psd1.
#>
[CmdletBinding()]
param(
    [string[]]$Name
)

$ErrorActionPreference = 'Stop'
$dependencies = Import-PowerShellDataFile -LiteralPath (Join-Path $PSScriptRoot 'Dependencies.psd1')
if (-not $Name) {
    $Name = @($dependencies.Keys)
}

[System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12

foreach ($moduleName in $Name) {
    $version = $dependencies[$moduleName]
    if (-not $version) {
        throw "No pinned version for '$moduleName' in Dependencies.psd1."
    }
    $installed = Get-Module -ListAvailable -Name $moduleName | Where-Object { $_.Version -eq [version]$version }
    if ($installed) {
        Write-Verbose "$moduleName $version is already installed."
        continue
    }

    Write-Information -MessageData "Installing $moduleName $version" -InformationAction Continue
    if ($PSVersionTable.PSEdition -eq 'Desktop' -and -not (Get-PackageProvider -ListAvailable -Name NuGet -ErrorAction SilentlyContinue | Where-Object { $_.Version -ge [version]'2.8.5.201' })) {
        Install-PackageProvider -Name NuGet -MinimumVersion '2.8.5.201' -Scope CurrentUser -Force | Out-Null
    }
    Install-Module -Name $moduleName -RequiredVersion $version -Repository PSGallery -Scope CurrentUser -Force -SkipPublisherCheck -AllowClobber
}
