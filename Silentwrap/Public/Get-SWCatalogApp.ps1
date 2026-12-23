function Get-SWCatalogApp {
    <#
    .SYNOPSIS
    Lists the apps Silentwrap can download from the vendor and package for you.

    .DESCRIPTION
    The catalog is a list of common apps that are in the public winget
    catalog (https://github.com/microsoft/winget-pkgs). For any of them,
    Save-SWCatalogInstaller downloads the newest installer from the vendor's
    own address and checks its SHA-256 against the winget manifest, and the
    file can then be packaged and tested like any other installer.

    This command works offline: it lists the catalog in the module.
    LatestVersion shows the newest version found by an earlier lookup, if
    there was one.

    .PARAMETER Name
    Only apps whose name or winget identifier matches. Wildcards are allowed.

    .PARAMETER Category
    Only apps in this category, for example Browsers or Utilities.

    .EXAMPLE
    Get-SWCatalogApp

    Lists the whole catalog.

    .EXAMPLE
    Get-SWCatalogApp -Name *vlc*

    Finds VLC media player.
    #>
    [CmdletBinding()]
    [OutputType('Silentwrap.CatalogApp')]
    param(
        [Parameter(Position = 0)]
        [SupportsWildcards()]
        [string]$Name = '*',

        [string]$Category
    )

    foreach ($entry in Get-SWCatalogData) {
        if (-not ($entry.Name -like $Name -or $entry.Id -like $Name)) {
            continue
        }
        if ($Category -and $entry.Category -ne $Category) {
            continue
        }
        $latest = ''
        $cached = Read-SWCatalogCache -Id $entry.Id -Architecture 'x64' -MaxAgeHours ([double]::MaxValue)
        if ($null -ne $cached) {
            $latest = [string]$cached.Version
        }
        $app = [pscustomobject]@{
            Id            = [string]$entry.Id
            Name          = [string]$entry.Name
            Publisher     = [string]$entry.Publisher
            Category      = [string]$entry.Category
            LatestVersion = $latest
            Match         = [string]$entry.Match
        }
        $app.PSObject.TypeNames.Insert(0, 'Silentwrap.CatalogApp')
        $app
    }
}
