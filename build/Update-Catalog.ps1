<#
.SYNOPSIS
Looks for new versions of the apps in catalog/catalog.json.

.DESCRIPTION
Microsoft's public winget catalog says what the newest version is. The
installer then comes from the vendor and has to have the SHA-256 that winget
lists, so a new version needs both to agree. catalog/sources.json says where
each app is in winget and which of its installers Silentwrap uses.

One app's problem is a warning and doesn't stop the others.

.PARAMETER Catalog
The catalog to update.

.PARAMETER Updates
The JSON file with the updates found. Written by a search, read by -Apply.

.PARAMETER Apply
Puts the updates in -Updates into the catalog, instead of searching.

.PARAMETER Id
With -Apply, the only apps to update: the ones that passed their test.
#>
[CmdletBinding()]
param(
    [string]$Catalog = (Join-Path $PSScriptRoot '../catalog/catalog.json'),

    [Parameter(Mandatory)]
    [string]$Updates,

    [switch]$Apply,

    [string[]]$Id = @()
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$winget = 'microsoft/winget-pkgs'
$agent = 'Silentwrap'

function Get-Optional {
    param($From, [string]$Name)
    if ($From.PSObject.Properties[$Name]) { $From.$Name }
}

function Get-WingetFolder {
    param([string]$PackageId)
    'manifests/{0}/{1}' -f $PackageId.Substring(0, 1).ToLowerInvariant(), $PackageId.Replace('.', '/')
}

function Get-NewestWingetVersion {
    param([string]$PackageId)
    $request = @{
        Uri       = "https://api.github.com/repos/$winget/contents/$(Get-WingetFolder $PackageId)"
        UserAgent = $agent
        Headers   = @{ Accept = 'application/vnd.github+json' }
    }
    if ($env:GITHUB_TOKEN) { $request.Headers.Authorization = "Bearer $env:GITHUB_TOKEN" }
    # The other folders are other packages, such as beta versions and languages.
    (Invoke-RestMethod @request) |
        Where-Object { $_.type -eq 'dir' -and $_.name -match '^\d+(\.\d+){1,3}$' } |
        Sort-Object { [version]$_.name } |
        Select-Object -Last 1 -ExpandProperty name
}

function Get-WingetInstaller {
    # The address and SHA-256 of each installer in a manifest.
    param([string]$PackageId, [string]$Version)
    $uri = "https://raw.githubusercontent.com/$winget/master/$(Get-WingetFolder $PackageId)/$Version/$PackageId.installer.yaml"
    $url = $null
    foreach ($line in (Invoke-RestMethod -Uri $uri -UserAgent $agent -MaximumRetryCount 4 -RetryIntervalSec 15) -split '\r?\n') {
        if ($line -match '^[\s-]*InstallerUrl:\s*(\S+)') { $url = $Matches[1].Trim('"', "'") }
        elseif ($url -and $line -match '^[\s-]*InstallerSha256:\s*([0-9A-Fa-f]{64})') {
            [pscustomobject]@{ Url = $url; Sha256 = $Matches[1].ToLowerInvariant() }
            $url = $null
        }
    }
}

function Get-ProductCode {
    param([string]$Msi)
    $windowsInstaller = New-Object -ComObject WindowsInstaller.Installer
    $call = [System.Reflection.BindingFlags]
    $database = $windowsInstaller.GetType().InvokeMember('OpenDatabase', $call::InvokeMethod, $null, $windowsInstaller, @($Msi, 0))
    $query = "SELECT ``Value`` FROM ``Property`` WHERE ``Property`` = 'ProductCode'"
    $view = $database.GetType().InvokeMember('OpenView', $call::InvokeMethod, $null, $database, @($query))
    $null = $view.GetType().InvokeMember('Execute', $call::InvokeMethod, $null, $view, $null)
    $record = $view.GetType().InvokeMember('Fetch', $call::InvokeMethod, $null, $view, $null)
    $code = $record.GetType().InvokeMember('StringData', $call::GetProperty, $null, $record, @(1))
    if ($code -notmatch '^\{[0-9A-F-]{36}\}$') { throw "The installer has the odd product code '$code'" }
    $code
}

function Find-Update {
    # The catalog's fields that change for a newer version. Nothing when there isn't one.
    param($App, $Source)
    $folder = Get-NewestWingetVersion $Source.winget
    $match = @(Get-WingetInstaller $Source.winget $folder | Where-Object { $_.Url -match $Source.url })
    if ($match.Count -ne 1) { throw "winget's $folder has $($match.Count) installers like ours, not 1" }
    $installer = $match[0]
    $null = $installer.Url -match $Source.url
    $version = if ($Matches.ContainsKey('version')) { $Matches.version } else { $folder }

    # Compared as numbers with 4 parts, so that 8.9 and 8.9.0 are the same.
    $number = { param($text) [version](($text.Split('.') + '0', '0', '0')[0..3] -join '.') }
    $new = & $number $version
    $old = & $number $App.version
    if ($new -lt $old -or ($new -eq $old -and $installer.Sha256 -eq $App.installer.sha256)) { return }

    $download = Get-Optional $Source 'download'
    $url = if ($download) { $download.Replace('{version}', $version) } else { $installer.Url }
    $name = [uri]::UnescapeDataString(([uri]$url).Segments[-1])
    $file = Join-Path ([System.IO.Path]::GetTempPath()) "$([guid]::NewGuid())-$name"
    try {
        # A mirror can cut a download short, so try more than once.
        foreach ($try in 1..3) {
            Invoke-WebRequest -Uri $url -OutFile $file -UseBasicParsing -UserAgent $agent -MaximumRetryCount 4 -RetryIntervalSec 15
            $hash = (Get-FileHash -LiteralPath $file).Hash.ToLowerInvariant()
            if ($hash -eq $installer.Sha256) { break }
        }
        if ($hash -ne $installer.Sha256) {
            throw "the vendor's file for $version has the SHA-256 $hash, but winget lists $($installer.Sha256). One of them may be behind, so this waits for the next run"
        }
        $fields = [ordered]@{
            version   = $version
            tested    = [datetime]::UtcNow.ToString('yyyy-MM-dd')
            url       = $url
            file_name = $name
            sha256    = $hash
        }
        if ($name -like '*.msi') { $fields.msi_product = Get-ProductCode $file }
        # 7-Zip 26.06 is 26.6 in its program file.
        if (Get-Optional $App 'detect_version') {
            $fields.detect_version = ($version.Split('.') | ForEach-Object { [int]$_ }) -join '.'
        }
        $fields
    }
    finally { Remove-Item -LiteralPath $file -ErrorAction Ignore }
}

function Edit-CatalogText {
    # Changes the text, not the parsed JSON, so that nothing else in the file moves.
    param([string]$Text, [string]$AppId, $Fields)
    $app = [regex]::new("(?s)(?<=\n    \{\n)      `"id`": `"$([regex]::Escape($AppId))`".*?(?=\n    \})")
    $found = $app.Matches($Text)
    if ($found.Count -ne 1) { throw "The catalog doesn't have one app called $AppId" }
    $block = $found[0].Value
    foreach ($field in $Fields.GetEnumerator()) {
        $value = [regex]::Match($block, "(?<=`"$($field.Key)`": `")[^`"]*")
        if (-not $value.Success) { throw "$AppId has no $($field.Key)" }
        $block = $block.Remove($value.Index, $value.Length).Insert($value.Index, $field.Value)
    }
    $Text.Remove($found[0].Index, $found[0].Length).Insert($found[0].Index, $block)
}

$Catalog = (Resolve-Path -LiteralPath $Catalog).Path
$text = [System.IO.File]::ReadAllText($Catalog).Replace("`r`n", "`n")

if ($Apply) {
    $found = Get-Content -LiteralPath $Updates -Raw | ConvertFrom-Json -AsHashtable
}
else {
    $sources = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../catalog/sources.json') -Raw | ConvertFrom-Json
    $found = [ordered]@{}
    foreach ($app in ($text | ConvertFrom-Json).apps) {
        try {
            $fields = Find-Update $app $sources.($app.id)
            if ($fields) {
                Write-Output "$($app.name): $($app.version) -> $($fields.version)"
                $found[$app.id] = $fields
            }
            else { Write-Output "$($app.name): $($app.version) is the newest" }
        }
        catch { Write-Output "::warning::Couldn't check $($app.name) for a new version: $_" }
    }
    ConvertTo-Json $found | Set-Content -LiteralPath $Updates
}

foreach ($appId in @($found.Keys)) {
    if ($Apply -and $appId -notin $Id) { continue }
    $text = Edit-CatalogText -Text $text -AppId $appId -Fields $found[$appId]
}
[System.IO.File]::WriteAllText($Catalog, $text)
