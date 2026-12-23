function Save-SWCatalogInstaller {
    <#
    .SYNOPSIS
    Downloads a catalog app's installer from the vendor and checks it against the winget catalog's SHA-256.

    .DESCRIPTION
    Finds the newest installer with Get-SWCatalogInstaller (or takes one from
    the pipeline), downloads it over https from the vendor's address in the
    winget manifest, and checks the file's SHA-256 against the manifest. A
    file that doesn't match is deleted and the command stops: it is not the
    file the winget community reviewed. That also happens when a vendor
    replaces the file behind an address that never changes (Chrome's
    enterprise MSI is one); try again once winget has the new hash.

    The installer is saved in Downloads\<Id>\<Version> in the Silentwrap
    folder (%LOCALAPPDATA%\Silentwrap), or in -DestinationPath. A file that is
    already there with the right hash is used again, not downloaded again.

    The result has the file's Path, ready for Invoke-Silentwrap, and the
    winget manifest's SilentArguments for an installer Silentwrap doesn't
    recognise.

    .PARAMETER Id
    The winget package identifier, for example VideoLAN.VLC.

    .PARAMETER InputObject
    A result of Get-SWCatalogInstaller, Get-SWCatalogApp or Get-SWInstalledApp.

    .PARAMETER Architecture
    x64 (the default), x86 or arm64.

    .PARAMETER DestinationPath
    The folder to save the installer in.

    .PARAMETER Refresh
    Asks GitHub for the newest version even when there is a recent cached answer.

    .EXAMPLE
    $vlc = Save-SWCatalogInstaller -Id VideoLAN.VLC
    Invoke-Silentwrap -Path $vlc.Path -OutputPath C:\Packages

    Downloads the newest VLC, checks it, then packages and tests it.

    .EXAMPLE
    Get-SWCatalogInstaller -Id 7zip.7zip | Save-SWCatalogInstaller -DestinationPath C:\Installers

    Downloads the newest 7-Zip into C:\Installers.
    #>
    [CmdletBinding(DefaultParameterSetName = 'Id', SupportsShouldProcess)]
    [OutputType('Silentwrap.CatalogDownload')]
    param(
        [Parameter(Mandatory, Position = 0, ParameterSetName = 'Id')]
        [ValidateNotNullOrEmpty()]
        [string]$Id,

        [Parameter(Mandatory, ValueFromPipeline, ParameterSetName = 'InputObject')]
        [object]$InputObject,

        [ValidateSet('x64', 'x86', 'arm64')]
        [string]$Architecture = 'x64',

        [string]$DestinationPath,

        [switch]$Refresh
    )

    process {
        $installer = $InputObject
        $lookupId = $Id
        if ($PSCmdlet.ParameterSetName -eq 'InputObject' -and -not [string](Get-SWPropertyValue $InputObject 'InstallerUrl')) {
            # A catalog app or a scan result: look up its newest installer.
            $lookupId = [string]$InputObject
            if ($InputObject -isnot [string]) {
                $lookupId = [string](Get-SWPropertyValue $InputObject 'CatalogId')
                if (-not $lookupId) {
                    $lookupId = [string](Get-SWPropertyValue $InputObject 'Id')
                }
            }
            if (-not $lookupId) {
                Write-Error -Message 'This app is not in the catalog, so Silentwrap can''t download it. Download its installer from the vendor and package it with Invoke-Silentwrap.' -Category InvalidArgument
                return
            }
        }
        if ($lookupId) {
            $problem = $null
            $installer = Get-SWCatalogInstaller -Id $lookupId -Architecture $Architecture -Refresh:$Refresh -ErrorAction SilentlyContinue -ErrorVariable problem
            if ($null -eq $installer) {
                foreach ($record in @($problem)) {
                    Write-Error -ErrorRecord $record
                }
                return
            }
        }
        foreach ($name in @('Id', 'Version', 'InstallerUrl', 'Sha256', 'FileName')) {
            if (-not [string](Get-SWPropertyValue $installer $name)) {
                Write-Error -Message "The installer details have no $name. Use the result of Get-SWCatalogInstaller." -Category InvalidArgument
                return
            }
        }
        $url = [string]$installer.InstallerUrl
        $expected = ([string]$installer.Sha256).ToUpperInvariant()
        if (-not $url.StartsWith('https://')) {
            Write-Error -Message "Silentwrap only downloads over https, and '$url' is not." -Category SecurityError
            return
        }

        $folder = $DestinationPath
        if (-not $folder) {
            $safeId = [string]$installer.Id
            $safeVersion = [string]$installer.Version
            foreach ($character in [System.IO.Path]::GetInvalidFileNameChars()) {
                $safeId = $safeId.Replace([string]$character, '_')
                $safeVersion = $safeVersion.Replace([string]$character, '_')
            }
            $folder = Join-Path -Path (Join-Path -Path (Join-Path -Path (Get-SWCachePath) -ChildPath 'Downloads') -ChildPath $safeId) -ChildPath ('{0}-{1}' -f $safeVersion, $installer.Architecture)
        }
        $path = Join-Path -Path $folder -ChildPath ([string]$installer.FileName)

        $reused = $false
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -eq $expected) {
                Write-Verbose "Using the installer downloaded earlier: $path"
                $reused = $true
            }
        }

        if (-not $reused) {
            if (-not $PSCmdlet.ShouldProcess($url, "Download $($installer.Name) $($installer.Version)")) {
                return
            }
            if (-not (Test-Path -LiteralPath $folder -PathType Container)) {
                New-Item -ItemType Directory -Path $folder -Force | Out-Null
            }
            $partial = $path + '.partial'
            try {
                Write-Verbose "Downloading $url"
                Invoke-SWCatalogWebRequest -Uri $url -OutFile $partial | Out-Null
                $actual = (Get-FileHash -LiteralPath $partial -Algorithm SHA256).Hash
                if ($actual -ne $expected) {
                    Remove-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue
                    throw ("The downloaded file's SHA-256 is {0}, but the winget catalog says {1}. The file was deleted. The vendor may have replaced the file since the catalog was updated; try again later, or download it yourself from {2}." -f $actual, $expected, $url)
                }
                Move-Item -LiteralPath $partial -Destination $path -Force
            }
            catch {
                Remove-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue
                Write-Error -Message $_.Exception.Message -Category InvalidData -TargetObject $url
                return
            }
        }

        $download = [pscustomobject]([ordered]@{
                Id              = [string]$installer.Id
                Name            = [string]$installer.Name
                Publisher       = [string]$installer.Publisher
                Version         = [string]$installer.Version
                Architecture    = [string]$installer.Architecture
                InstallerKind   = [string]$installer.InstallerKind
                Path            = $path
                Sha256          = $expected
                Verified        = $true
                InstallerUrl    = $url
                SilentArguments = [string](Get-SWPropertyValue $installer 'SilentArguments')
                ManifestUrl     = [string](Get-SWPropertyValue $installer 'ManifestUrl')
                Notes           = @(Get-SWPropertyValue $installer 'Notes' | Where-Object { $_ })
            })
        $download.PSObject.TypeNames.Insert(0, 'Silentwrap.CatalogDownload')
        $download
    }
}
