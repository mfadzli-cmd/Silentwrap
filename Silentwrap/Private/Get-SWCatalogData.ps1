# Helpers for the app catalog: the list in Data/Catalog.psd1, the winget
# manifests it points to, and the cache of what was looked up.

$script:SWWingetRepository = 'microsoft/winget-pkgs'
$script:SWWingetBranch = 'master'

function Get-SWCatalogData {
    <#
    .SYNOPSIS
    Returns the catalog entries from Data/Catalog.psd1.

    .PARAMETER Path
    Another catalog file, for tests.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [string]$Path = (Join-Path -Path $script:SWModuleRoot -ChildPath 'Data/Catalog.psd1')
    )

    $data = Import-PowerShellDataFile -LiteralPath $Path
    return @($data.Apps)
}

function Get-SWCatalogEntry {
    <#
    .SYNOPSIS
    Returns the catalog entry for a winget identifier, or $null.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Id
    )

    foreach ($entry in Get-SWCatalogData) {
        if ($entry.Id -eq $Id) {
            return $entry
        }
    }
    return $null
}

function Get-SWWingetManifestPath {
    <#
    .SYNOPSIS
    Returns a package's folder in the winget-pkgs repository, for example manifests/v/VideoLAN/VLC.

    .DESCRIPTION
    winget-pkgs keeps a package under the lower-case first letter of its
    identifier, then one folder for each dot-separated part.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('^[^./\\\s][^/\\\s]*$')]
        [string]$Id
    )

    $parts = $Id.Split('.')
    if (@($parts | Where-Object { $_ -eq '' -or $_ -eq '..' }).Count -gt 0) {
        throw "'$Id' is not a winget package identifier."
    }
    return ('manifests/{0}/{1}' -f $Id.Substring(0, 1).ToLowerInvariant(), ($parts -join '/'))
}

function Get-SWCatalogGitHubToken {
    <#
    .SYNOPSIS
    Returns a GitHub token from SILENTWRAP_GITHUB_TOKEN or GITHUB_TOKEN, or an empty string.

    .DESCRIPTION
    GitHub lets a computer make 60 API requests an hour without a token.
    Silentwrap needs one request to find an app's newest version, and caches
    the answer, so most people never need a token. A token (no scopes needed)
    raises the limit to 5,000 an hour, for example on a build agent.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    if ($env:SILENTWRAP_GITHUB_TOKEN) {
        return [string]$env:SILENTWRAP_GITHUB_TOKEN
    }
    if ($env:GITHUB_TOKEN) {
        return [string]$env:GITHUB_TOKEN
    }
    return ''
}

function Invoke-SWCatalogWebRequest {
    <#
    .SYNOPSIS
    Reads a web address for the catalog, or downloads it to a file.

    .DESCRIPTION
    Returns an object with StatusCode and Content. A missing page (404)
    returns StatusCode 404 instead of an error, because looking for a
    manifest that isn't there is normal. Any other failure is an error that
    says what was being fetched.

    The GitHub token (if set) is sent only to api.github.com.

    .PARAMETER Uri
    The https address.

    .PARAMETER OutFile
    Save the response to this file instead of returning it.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [uri]$Uri,

        [string]$OutFile
    )

    if ($Uri.Scheme -ne 'https') {
        throw "Silentwrap only downloads over https, and '$Uri' is not."
    }
    $headers = @{ 'User-Agent' = 'Silentwrap' }
    $isGitHubApi = $Uri.Host -eq 'api.github.com'
    if ($isGitHubApi) {
        $headers['Accept'] = 'application/vnd.github+json'
        $token = Get-SWCatalogGitHubToken
        if ($token) {
            $headers['Authorization'] = 'Bearer ' + $token
        }
    }

    $previousProgress = $ProgressPreference
    $ProgressPreference = 'SilentlyContinue'
    try {
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
        $parameters = @{
            Uri             = $Uri
            Headers         = $headers
            UseBasicParsing = $true
            TimeoutSec      = 600
            ErrorAction     = 'Stop'
        }
        if ($OutFile) {
            Invoke-WebRequest @parameters -OutFile $OutFile | Out-Null
            return [pscustomobject]@{ StatusCode = 200; Content = $null }
        }
        $response = Invoke-WebRequest @parameters
        $content = $response.Content
        if ($content -is [byte[]]) {
            $content = [System.Text.Encoding]::UTF8.GetString($content)
        }
        return [pscustomobject]@{ StatusCode = [int]$response.StatusCode; Content = [string]$content }
    }
    catch {
        $status = 0
        $remaining = $null
        $response = $null
        if ($_.Exception.PSObject.Properties['Response']) {
            $response = $_.Exception.Response
        }
        if ($null -ne $response) {
            try {
                $status = [int]$response.StatusCode
            }
            catch {
                $status = 0
            }
            try {
                $values = $null
                if ($response.Headers -is [System.Net.WebHeaderCollection]) {
                    $remaining = $response.Headers['X-RateLimit-Remaining']
                }
                elseif ($response.Headers.TryGetValues('X-RateLimit-Remaining', [ref]$values)) {
                    $remaining = @($values)[0]
                }
            }
            catch {
                $remaining = $null
            }
        }
        if ($status -eq 404) {
            return [pscustomobject]@{ StatusCode = 404; Content = $null }
        }
        if ($isGitHubApi -and $status -in @(403, 429) -and [string]$remaining -eq '0') {
            throw ('GitHub''s limit of 60 lookups an hour from this computer has been reached, so Silentwrap can''t check for new versions right now. Try again within the hour, or set the SILENTWRAP_GITHUB_TOKEN environment variable to a GitHub token (it needs no permissions) for a higher limit.')
        }
        $reason = $_.Exception.Message
        throw ('Could not download {0}: {1}' -f $Uri, $reason)
    }
    finally {
        $ProgressPreference = $previousProgress
    }
}

function Get-SWWingetVersion {
    <#
    .SYNOPSIS
    Lists the versions of a winget package, newest first.

    .DESCRIPTION
    Reads the package's folder in winget-pkgs through the GitHub API. A
    version folder's name starts with a digit; other folders are other
    packages (Google.Chrome.Beta under Google/Chrome, or the x64 and
    arm64 packages under Microsoft/DotNet/DesktopRuntime/8), and
    are left out.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)]
        [string]$Id
    )

    $folder = Get-SWWingetManifestPath -Id $Id
    $escaped = (($folder -split '/') | ForEach-Object { [uri]::EscapeDataString($_) }) -join '/'
    $uri = 'https://api.github.com/repos/{0}/contents/{1}?ref={2}' -f $script:SWWingetRepository, $escaped, $script:SWWingetBranch
    $response = Invoke-SWCatalogWebRequest -Uri $uri
    if ($response.StatusCode -eq 404) {
        throw "The winget catalog has no package '$Id'."
    }
    # ForEach-Object unrolls the array: Windows PowerShell 5.1's ConvertFrom-Json
    # writes a JSON array as one object.
    $items = @($response.Content | ConvertFrom-Json | ForEach-Object { $_ })
    $versions = @(
        foreach ($item in $items) {
            if ([string]$item.type -eq 'dir' -and [string]$item.name -match '^\d') {
                [string]$item.name
            }
        }
    )
    # Newest first; callers collect the list with @().
    Sort-SWVersionDescending -Version $versions
}

function Sort-SWVersionDescending {
    <#
    .SYNOPSIS
    Sorts version texts newest first.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseApprovedVerbs', '', Justification = 'Private helper; Sort is the clearest name.')]
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [AllowEmptyCollection()]
        [string[]]$Version = @()
    )

    # Sort by the numbers, each padded to the same width, so 10 comes after 9.
    $sorted = @($Version | Sort-Object -Descending -Property @{
            Expression = { ((ConvertTo-SWVersionPart -Version $_) | ForEach-Object { $_.ToString('D19') }) -join '.' }
        }, @{ Expression = { $_ } })
    return $sorted
}

function Get-SWWingetManifest {
    <#
    .SYNOPSIS
    Reads the installer manifest of one version of a winget package.

    .DESCRIPTION
    Returns the parsed manifest, with ManifestUrl added, or $null when this
    version has no installer manifest.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [string]$Id,

        [Parameter(Mandatory)]
        [string]$Version
    )

    if ($Version -match '[/\\]' -or $Version -eq '..' -or $Version -eq '.') {
        throw "'$Version' is not a version."
    }
    $folder = Get-SWWingetManifestPath -Id $Id
    foreach ($name in @("$Id.installer.yaml", "$Id.yaml")) {
        $uri = 'https://raw.githubusercontent.com/{0}/{1}/{2}/{3}/{4}' -f $script:SWWingetRepository, $script:SWWingetBranch, $folder, $Version, $name
        $response = Invoke-SWCatalogWebRequest -Uri $uri
        if ($response.StatusCode -ne 404) {
            $manifest = ConvertFrom-SWWingetYaml -Yaml $response.Content
            $manifest['ManifestUrl'] = ('https://github.com/{0}/blob/{1}/{2}/{3}/{4}' -f $script:SWWingetRepository, $script:SWWingetBranch, $folder, $Version, $name)
            return $manifest
        }
    }
    return $null
}

function Get-SWWingetInstallerKind {
    <#
    .SYNOPSIS
    Returns Msi or Exe for a winget installer type Silentwrap can package, or $null.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyString()]
        [string]$InstallerType
    )

    switch ($InstallerType.ToLowerInvariant()) {
        { $_ -in @('msi', 'wix') } { return 'Msi' }
        { $_ -in @('exe', 'nullsoft', 'inno', 'burn') } { return 'Exe' }
    }
    return $null
}

function Select-SWWingetInstaller {
    <#
    .SYNOPSIS
    Picks the installer to package from a winget installer manifest.

    .DESCRIPTION
    Values at the top of the manifest apply to every installer that doesn't
    set its own. Of the .msi and .exe installers (MSIX, zip and portable
    apps can't be packaged this way), it prefers, in order:

    1. a machine-wide installer, which is what Intune runs as SYSTEM,
    2. the requested architecture (an x86 installer runs on x64 Windows),
    3. English (United States), or no language,
    4. the catalog entry's preferred kind, Msi by default.

    Returns $null when there is no installer Silentwrap can use.

    .PARAMETER Manifest
    The parsed installer manifest.

    .PARAMETER Architecture
    x64, x86 or arm64.

    .PARAMETER Prefer
    Msi or Exe.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Manifest,

        [ValidateSet('x64', 'x86', 'arm64')]
        [string]$Architecture = 'x64',

        [ValidateSet('Msi', 'Exe')]
        [string]$Prefer = 'Msi'
    )

    $inherited = @('InstallerType', 'Scope', 'InstallerLocale', 'ProductCode', 'AppsAndFeaturesEntries', 'ElevationRequirement', 'InstallModes', 'NestedInstallerType')
    $architectureRank = @{
        'x64'   = @{ x64 = 0; x86 = 1; neutral = 1 }
        'x86'   = @{ x86 = 0; neutral = 1 }
        'arm64' = @{ arm64 = 0; x64 = 1; neutral = 1; x86 = 2 }
    }[$Architecture]

    $candidates = @()
    $position = 0
    foreach ($installer in @($Manifest['Installers'])) {
        if ($installer -isnot [hashtable]) {
            continue
        }
        $merged = @{}
        foreach ($key in $installer.Keys) {
            $merged[$key] = $installer[$key]
        }
        foreach ($key in $inherited) {
            if (-not $merged.ContainsKey($key) -and $Manifest.ContainsKey($key)) {
                $merged[$key] = $Manifest[$key]
            }
        }
        # Switches merge key by key.
        $switches = @{}
        foreach ($source in @($Manifest['InstallerSwitches'], $installer['InstallerSwitches'])) {
            if ($source -is [hashtable]) {
                foreach ($key in $source.Keys) {
                    $switches[$key] = [string]$source[$key]
                }
            }
        }
        $merged['InstallerSwitches'] = $switches

        $kind = Get-SWWingetInstallerKind -InstallerType ([string]$merged['InstallerType'])
        $arch = ([string]$merged['Architecture']).ToLowerInvariant()
        if (-not $kind -or -not $architectureRank.ContainsKey($arch)) {
            continue
        }
        if (-not ([string]$merged['InstallerUrl']).StartsWith('https://') -or ([string]$merged['InstallerSha256']) -notmatch '^[0-9A-Fa-f]{64}$') {
            continue
        }
        $scope = ([string]$merged['Scope']).ToLowerInvariant()
        $scopeRank = 1
        if ($scope -eq 'machine') {
            $scopeRank = 0
        }
        elseif ($scope -eq 'user') {
            $scopeRank = 2
        }
        $locale = [string]$merged['InstallerLocale']
        $localeRank = 3
        if ($locale -eq 'en-US') {
            $localeRank = 0
        }
        elseif (-not $locale) {
            $localeRank = 1
        }
        elseif ($locale -like 'en*') {
            $localeRank = 2
        }
        $kindRank = 1
        if ($kind -eq $Prefer) {
            $kindRank = 0
        }
        $merged['Kind'] = $kind
        $candidates += [pscustomobject]@{
            Installer = $merged
            Scope     = $scopeRank
            Arch      = $architectureRank[$arch]
            Locale    = $localeRank
            KindRank  = $kindRank
            Position  = $position
        }
        $position++
    }

    if ($candidates.Count -eq 0) {
        return $null
    }
    $best = $candidates | Sort-Object -Property Scope, Arch, Locale, KindRank, Position | Select-Object -First 1
    return $best.Installer
}

function Get-SWCatalogFileName {
    <#
    .SYNOPSIS
    Chooses the file name for a downloaded installer.

    .DESCRIPTION
    Uses the name in the download address when it ends in .msi or .exe, as
    the vendor named it. Some addresses have no file name (for example a
    redirect with a query string); then it is <Id>-<Version>.<msi|exe>.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$Url,

        [Parameter(Mandatory)]
        [string]$Id,

        [Parameter(Mandatory)]
        [string]$Version,

        [Parameter(Mandatory)]
        [ValidateSet('Msi', 'Exe')]
        [string]$Kind
    )

    $extension = '.' + $Kind.ToLowerInvariant()
    $name = ''
    try {
        $name = [uri]::UnescapeDataString(([uri]$Url).Segments[-1])
    }
    catch {
        $name = ''
    }
    if ([System.IO.Path]::GetExtension($name) -ne $extension) {
        $name = '{0}-{1}{2}' -f $Id, $Version, $extension
    }
    foreach ($character in [System.IO.Path]::GetInvalidFileNameChars()) {
        $name = $name.Replace([string]$character, '_')
    }
    return $name
}

function Get-SWCatalogCacheFile {
    <#
    .SYNOPSIS
    Returns the file that caches what Get-SWCatalogInstaller found for an app.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$Id,

        [Parameter(Mandatory)]
        [string]$Architecture
    )

    $safe = $Id
    foreach ($character in [System.IO.Path]::GetInvalidFileNameChars()) {
        $safe = $safe.Replace([string]$character, '_')
    }
    return Join-Path -Path (Join-Path -Path (Get-SWCachePath) -ChildPath 'Catalog') -ChildPath ('{0}.{1}.json' -f $safe, $Architecture)
}

function Read-SWCatalogCache {
    <#
    .SYNOPSIS
    Returns what an earlier lookup found for an app, or $null when there is none or it is too old.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Id,

        [Parameter(Mandatory)]
        [string]$Architecture,

        [double]$MaxAgeHours = 12
    )

    $path = Get-SWCatalogCacheFile -Id $Id -Architecture $Architecture
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        return $null
    }
    try {
        $cached = Get-Content -LiteralPath $path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        Write-Verbose "Ignoring the catalog cache '$path': $($_.Exception.Message)"
        return $null
    }
    # The time is kept as Unix seconds, because ConvertFrom-Json in
    # PowerShell 7 turns date text into local DateTime values.
    $seconds = 0L
    if ($null -eq $cached -or -not [long]::TryParse([string]$cached.ResolvedAtUnix, [ref]$seconds)) {
        return $null
    }
    $age = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - $seconds
    if ($MaxAgeHours -lt [double]::MaxValue -and ($age -lt 0 -or $age -gt $MaxAgeHours * 3600)) {
        return $null
    }
    return $cached
}

function Write-SWCatalogCache {
    <#
    .SYNOPSIS
    Saves what a lookup found for an app, so the next lookup needn't ask GitHub again.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [object]$Installer
    )

    $path = Get-SWCatalogCacheFile -Id $Installer.Id -Architecture $Installer.RequestedArchitecture
    if (-not $PSCmdlet.ShouldProcess($path, 'Save catalog lookup')) {
        return
    }
    try {
        $folder = Split-Path -Path $path -Parent
        if (-not (Test-Path -LiteralPath $folder -PathType Container)) {
            New-Item -ItemType Directory -Path $folder -Force | Out-Null
        }
        $values = [ordered]@{}
        foreach ($property in $Installer.PSObject.Properties) {
            $values[$property.Name] = $property.Value
        }
        [System.IO.File]::WriteAllText($path, ($values | ConvertTo-Json -Depth 4), (New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false))
    }
    catch {
        Write-Verbose "The catalog lookup was not cached: $($_.Exception.Message)"
    }
}
