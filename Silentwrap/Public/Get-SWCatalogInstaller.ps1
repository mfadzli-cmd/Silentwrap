function Get-SWCatalogInstaller {
    <#
    .SYNOPSIS
    Finds the newest installer for a catalog app: its version, the vendor's download address and its SHA-256.

    .DESCRIPTION
    Looks up the app in the public winget catalog
    (https://github.com/microsoft/winget-pkgs): lists its versions, reads the
    newest version's installer manifest, and picks the installer to package.
    It prefers a machine-wide installer (what Intune runs as SYSTEM), the
    requested architecture, English, and an MSI where there is a choice.

    Nothing is downloaded here; Save-SWCatalogInstaller downloads and checks
    the file. The answer is cached for 12 hours in the Silentwrap folder, so
    looking at the same app again doesn't ask GitHub again. GitHub allows 60
    lookups an hour from one computer without a token; set
    SILENTWRAP_GITHUB_TOKEN to a GitHub token for more.

    SilentArguments are the silent switches from the winget manifest, if it
    has any. Silentwrap's own detection still decides the switches for an
    installer it recognises; these are a starting point for one it doesn't.

    .PARAMETER Id
    The winget package identifier, for example VideoLAN.VLC. See
    Get-SWCatalogApp. An identifier that isn't in Silentwrap's catalog works
    too, if winget has it.

    .PARAMETER Architecture
    x64 (the default), x86 or arm64.

    .PARAMETER Version
    A particular version instead of the newest.

    .PARAMETER Refresh
    Asks GitHub again even when there is a recent cached answer.

    .EXAMPLE
    Get-SWCatalogInstaller -Id VideoLAN.VLC

    Shows the newest VLC version and where its installer comes from.

    .EXAMPLE
    Get-SWCatalogApp -Category Browsers | Get-SWCatalogInstaller

    Looks up the newest version of every browser in the catalog.
    #>
    [CmdletBinding()]
    [OutputType('Silentwrap.CatalogInstaller')]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [ValidateNotNullOrEmpty()]
        [string]$Id,

        [ValidateSet('x64', 'x86', 'arm64')]
        [string]$Architecture = 'x64',

        [string]$Version,

        [switch]$Refresh
    )

    process {
        $entry = Get-SWCatalogEntry -Id $Id
        if (-not $Version -and -not $Refresh) {
            $cached = Read-SWCatalogCache -Id $Id -Architecture $Architecture
            if ($null -ne $cached) {
                Write-Verbose "Using the lookup of $Id from the last 12 hours."
                $cached.PSObject.TypeNames.Insert(0, 'Silentwrap.CatalogInstaller')
                $cached
                return
            }
        }

        $prefer = 'Msi'
        if ($null -ne $entry -and $entry.ContainsKey('Prefer')) {
            $prefer = [string]$entry.Prefer
        }

        try {
            $versions = @($Version)
            if (-not $Version) {
                Write-Verbose "Listing the versions of $Id in the winget catalog."
                $versions = @(Get-SWWingetVersion -Id $Id)
                if ($versions.Count -eq 0) {
                    throw "The winget catalog has no versions of '$Id'."
                }
            }

            # The newest folder is occasionally incomplete while winget-pkgs
            # is being updated, so look a little further back if needed.
            $manifest = $null
            $installer = $null
            foreach ($candidate in @($versions | Select-Object -First 3)) {
                Write-Verbose "Reading the installer manifest of $Id $candidate."
                $manifest = Get-SWWingetManifest -Id $Id -Version $candidate
                if ($null -eq $manifest) {
                    continue
                }
                $installer = Select-SWWingetInstaller -Manifest $manifest -Architecture $Architecture -Prefer $prefer
                if ($null -ne $installer) {
                    break
                }
            }
            if ($null -eq $manifest) {
                throw "The winget catalog has no installer manifest for '$Id' $($versions[0])."
            }
            if ($null -eq $installer) {
                throw "The winget catalog has no .msi or .exe installer of '$Id' for $Architecture that Silentwrap can package (it may be an MSIX, zip or portable app)."
            }
        }
        catch {
            Write-Error -Message $_.Exception.Message -Category ResourceUnavailable -TargetObject $Id
            return
        }

        $packageVersion = [string]$manifest['PackageVersion']
        $switches = $installer['InstallerSwitches']
        $silent = [string]$switches['Silent']
        if (-not $silent) {
            $silent = [string]$switches['SilentWithProgress']
        }
        if ($silent -and $switches['Custom']) {
            $silent = ('{0} {1}' -f $silent, $switches['Custom']).Trim()
        }
        $displayName = ''
        $displayVersion = ''
        $entries = @($installer['AppsAndFeaturesEntries'] | Where-Object { $_ -is [hashtable] })
        if ($entries.Count -gt 0) {
            $displayName = [string]$entries[0]['DisplayName']
            $displayVersion = [string]$entries[0]['DisplayVersion']
        }

        $name = $Id
        $publisher = ''
        $category = ''
        if ($null -ne $entry) {
            $name = [string]$entry.Name
            $publisher = [string]$entry.Publisher
            $category = [string]$entry.Category
        }
        $notes = @()
        if ([string]$installer['Scope'] -eq 'user') {
            $notes += 'This installer installs for the signed-in user only. Intune runs Win32 apps as SYSTEM, so deploy it in the user context, or choose another app.'
        }
        if ([string]$installer['Kind'] -eq 'Exe' -and -not $silent) {
            $notes += 'The winget manifest lists no silent switches for this installer.'
        }

        $result = [pscustomobject]([ordered]@{
                Id                    = $Id
                Name                  = $name
                Publisher             = $publisher
                Category              = $category
                Version               = $packageVersion
                DisplayName           = $displayName
                DisplayVersion        = $displayVersion
                Architecture          = [string]$installer['Architecture']
                RequestedArchitecture = $Architecture
                Scope                 = [string]$installer['Scope']
                InstallerKind         = [string]$installer['Kind']
                WingetInstallerType   = [string]$installer['InstallerType']
                InstallerUrl          = [string]$installer['InstallerUrl']
                Sha256                = ([string]$installer['InstallerSha256']).ToUpperInvariant()
                FileName              = Get-SWCatalogFileName -Url ([string]$installer['InstallerUrl']) -Id $Id -Version $packageVersion -Kind ([string]$installer['Kind'])
                SilentArguments       = $silent
                ProductCode           = [string]$installer['ProductCode']
                ManifestUrl           = [string]$manifest['ManifestUrl']
                Notes                 = $notes
                ResolvedAtUnix        = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
            })
        if (-not $Version) {
            Write-SWCatalogCache -Installer $result
        }
        $result.PSObject.TypeNames.Insert(0, 'Silentwrap.CatalogInstaller')
        $result
    }
}
