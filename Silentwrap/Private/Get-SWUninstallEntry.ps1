function Get-SWUninstallEntry {
    <#
    .SYNOPSIS
    Reads the apps listed in Apps & features (the Uninstall registry keys) on this PC.

    .DESCRIPTION
    Reads the 64-bit and 32-bit machine-wide lists and the current user's
    list. Entries Windows hides from Apps & features are left out: system
    components, updates and hotfixes, and entries that belong to another
    entry (ParentKeyName). Returns nothing on systems without a registry.

    It only reads; it never changes the registry.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    if (-not (Test-SWIsWindows)) {
        return
    }

    $sources = @(
        @{ Hive = [Microsoft.Win32.RegistryHive]::LocalMachine; View = [Microsoft.Win32.RegistryView]::Registry64; Scope = 'Machine'; Bits = '64-bit' }
        @{ Hive = [Microsoft.Win32.RegistryHive]::LocalMachine; View = [Microsoft.Win32.RegistryView]::Registry32; Scope = 'Machine'; Bits = '32-bit' }
        @{ Hive = [Microsoft.Win32.RegistryHive]::CurrentUser; View = [Microsoft.Win32.RegistryView]::Default; Scope = 'User'; Bits = '' }
    )
    $subKeyPath = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'
    $seen = @{}

    foreach ($source in $sources) {
        $base = $null
        $list = $null
        try {
            $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey($source.Hive, $source.View)
            $list = $base.OpenSubKey($subKeyPath)
            if ($null -eq $list) {
                continue
            }
            foreach ($keyName in $list.GetSubKeyNames()) {
                $key = $null
                try {
                    $key = $list.OpenSubKey($keyName)
                    if ($null -eq $key) {
                        continue
                    }
                    $displayName = [string]$key.GetValue('DisplayName')
                    if (-not $displayName.Trim()) {
                        continue
                    }
                    if ([string]$key.GetValue('SystemComponent') -eq '1' -or [string]$key.GetValue('ParentKeyName')) {
                        continue
                    }
                    if ([string]$key.GetValue('ReleaseType') -in @('Update', 'Hotfix', 'Security Update', 'Service Pack')) {
                        continue
                    }
                    # On 32-bit Windows both views are the same list.
                    $identity = '{0}|{1}|{2}' -f $source.Hive, $keyName, $displayName
                    if ($seen.ContainsKey($identity)) {
                        continue
                    }
                    $seen[$identity] = $true

                    [pscustomobject]@{
                        DisplayName      = $displayName.Trim()
                        DisplayVersion   = ([string]$key.GetValue('DisplayVersion')).Trim()
                        Publisher        = ([string]$key.GetValue('Publisher')).Trim()
                        Scope            = $source.Scope
                        Bits             = $source.Bits
                        KeyName          = $keyName
                        WindowsInstaller = [string]$key.GetValue('WindowsInstaller') -eq '1'
                        UninstallString  = [string]$key.GetValue('UninstallString')
                    }
                }
                catch {
                    Write-Verbose "Skipping the uninstall entry '$keyName': $($_.Exception.Message)"
                }
                finally {
                    if ($null -ne $key) {
                        $key.Dispose()
                    }
                }
            }
        }
        catch {
            Write-Verbose "Could not read the $($source.Scope) $($source.Bits) app list: $($_.Exception.Message)"
        }
        finally {
            if ($null -ne $list) {
                $list.Dispose()
            }
            if ($null -ne $base) {
                $base.Dispose()
            }
        }
    }
}

function Find-SWCatalogMatch {
    <#
    .SYNOPSIS
    Returns the catalog entry an installed app's name belongs to, or $null.

    .PARAMETER DisplayName
    The name in Apps & features.

    .PARAMETER Catalog
    The catalog entries (Get-SWCatalogData).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$DisplayName,

        [Parameter(Mandatory)]
        [object[]]$Catalog
    )

    foreach ($entry in $Catalog) {
        if ($DisplayName -notmatch $entry.Match) {
            continue
        }
        if ($entry.ContainsKey('Exclude') -and $entry.Exclude -and $DisplayName -match $entry.Exclude) {
            continue
        }
        return $entry
    }
    return $null
}
