function Get-SWInstalledApp {
    <#
    .SYNOPSIS
    Scans this PC's installed apps, and suggests which catalog apps to package or update.

    .DESCRIPTION
    Reads the apps in Apps & features (the Uninstall registry keys: 64-bit,
    32-bit and the current user's) and finds the ones in Silentwrap's
    catalog. With -CheckLatest it also looks up each one's newest version in
    the winget catalog and compares it with the installed version, so you
    can see which apps have an update to package.

    Status is one of:
      Update available    the catalog has a newer version
      Up to date          the installed version is the newest
      Newer than catalog  the installed version is newer than winget's
      Not checked         no lookup yet; use -CheckLatest
      Lookup failed       the newest version could not be found (see Detail)
      Not in catalog      only with -All: Silentwrap can't download this app
                          for you, but can still package its installer

    The scan only reads the registry. Nothing is installed or changed, and
    nothing about this PC is sent anywhere: a lookup asks GitHub only for
    the catalog app's winget manifest.

    .PARAMETER CheckLatest
    Looks up the newest version of each catalog app found. Recent lookups
    are reused (12 hours).

    .PARAMETER All
    Also lists the installed apps that are not in the catalog.

    .PARAMETER Architecture
    The architecture to look up: x64 (the default), x86 or arm64.

    .EXAMPLE
    Get-SWInstalledApp -CheckLatest

    Lists the catalog apps on this PC, with the ones that have an update first.

    .EXAMPLE
    Get-SWInstalledApp -CheckLatest | Where-Object Status -eq 'Update available' | Save-SWCatalogInstaller

    Downloads the newest installer of every app that has an update.
    #>
    [CmdletBinding()]
    [OutputType('Silentwrap.InstalledApp')]
    param(
        [switch]$CheckLatest,

        [switch]$All,

        [ValidateSet('x64', 'x86', 'arm64')]
        [string]$Architecture = 'x64'
    )

    if (-not (Test-SWIsWindows)) {
        Write-Error -Message 'Scanning installed apps needs Windows.' -Category NotImplemented
        return
    }

    $catalog = @(Get-SWCatalogData)
    $entries = @(Get-SWUninstallEntry)
    Write-Verbose ('{0} apps in Apps & features.' -f $entries.Count)

    # One row per catalog app: the newest installed copy, when there are several.
    $matched = [ordered]@{}
    $others = @()
    foreach ($item in $entries) {
        $entry = Find-SWCatalogMatch -DisplayName $item.DisplayName -Catalog $catalog
        if ($null -eq $entry) {
            $others += $item
            continue
        }
        if (-not $matched.Contains($entry.Id)) {
            $matched[$entry.Id] = @{ Entry = $entry; Items = @() }
        }
        $matched[$entry.Id].Items += $item
    }

    $rows = @()
    $index = 0
    $lookupProblem = ''
    foreach ($id in @($matched.Keys)) {
        $index++
        $entry = $matched[$id].Entry
        $items = @($matched[$id].Items)
        $installed = $items[0]
        foreach ($item in $items) {
            if ((Compare-SWVersion -Version $item.DisplayVersion -Other $installed.DisplayVersion) -eq 1) {
                $installed = $item
            }
        }

        $latest = $null
        $detail = ''
        if ($CheckLatest -and -not $lookupProblem) {
            Write-Progress -Activity 'Checking for newer versions' -Status $entry.Name -PercentComplete ([int](100 * ($index - 1) / [System.Math]::Max(1, $matched.Count)))
            $problem = $null
            $latest = Get-SWCatalogInstaller -Id $id -Architecture $Architecture -ErrorAction SilentlyContinue -ErrorVariable problem
            if ($null -eq $latest) {
                $detail = (@($problem) | Select-Object -First 1 | ForEach-Object { $_.ToString() })
                # The rate limit applies to every lookup after it, so stop asking.
                if ($detail -match 'limit of 60') {
                    $lookupProblem = $detail
                }
            }
        }
        elseif ($lookupProblem) {
            $detail = $lookupProblem
        }
        else {
            $latest = Read-SWCatalogCache -Id $id -Architecture $Architecture
        }

        $latestVersion = ''
        $compareWith = ''
        if ($null -ne $latest) {
            $latestVersion = [string]$latest.Version
            $compareWith = [string](Get-SWPropertyValue $latest 'DisplayVersion')
            if (-not $compareWith) {
                $compareWith = $latestVersion
            }
        }

        $status = 'Not checked'
        if ($detail) {
            $status = 'Lookup failed'
        }
        elseif ($null -ne $latest) {
            switch (Compare-SWVersion -Version $installed.DisplayVersion -Other $compareWith) {
                -1 { $status = 'Update available' }
                0 { $status = 'Up to date' }
                1 { $status = 'Newer than catalog' }
                default {
                    $status = 'Not checked'
                    $detail = 'The installed version can''t be compared.'
                }
            }
        }
        if ($items.Count -gt 1) {
            $detail = (('{0} copies installed: {1}.' -f $items.Count, ((@($items | ForEach-Object { '{0} {1} ({2} {3})' -f $_.DisplayName, $_.DisplayVersion, $_.Scope, $_.Bits })) -join '; ')) + ' ' + $detail).Trim()
        }

        $rows += [pscustomobject]([ordered]@{
                Name             = [string]$entry.Name
                InstalledVersion = [string]$installed.DisplayVersion
                LatestVersion    = $latestVersion
                Status           = $status
                CatalogId        = [string]$entry.Id
                DisplayName      = [string]$installed.DisplayName
                Publisher        = [string]$installed.Publisher
                Scope            = [string]$installed.Scope
                Bits             = [string]$installed.Bits
                Detail           = $detail
            })
    }
    if ($CheckLatest) {
        Write-Progress -Activity 'Checking for newer versions' -Completed
    }

    $order = @{ 'Update available' = 0; 'Lookup failed' = 1; 'Not checked' = 2; 'Newer than catalog' = 3; 'Up to date' = 4 }
    foreach ($row in @($rows | Sort-Object -Property @{ Expression = { $order[$_.Status] } }, Name)) {
        # Pipes into Get-SWCatalogInstaller and Save-SWCatalogInstaller by Id.
        $row | Add-Member -MemberType AliasProperty -Name Id -Value CatalogId
        $row.PSObject.TypeNames.Insert(0, 'Silentwrap.InstalledApp')
        $row
    }

    if ($All) {
        foreach ($item in @($others | Sort-Object -Property DisplayName)) {
            $row = [pscustomobject]([ordered]@{
                    Name             = [string]$item.DisplayName
                    InstalledVersion = [string]$item.DisplayVersion
                    LatestVersion    = ''
                    Status           = 'Not in catalog'
                    CatalogId        = ''
                    DisplayName      = [string]$item.DisplayName
                    Publisher        = [string]$item.Publisher
                    Scope            = [string]$item.Scope
                    Bits             = [string]$item.Bits
                    Detail           = ''
                })
            $row.PSObject.TypeNames.Insert(0, 'Silentwrap.InstalledApp')
            $row
        }
    }
}
