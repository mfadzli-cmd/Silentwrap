function Get-SWPackageHistory {
    <#
    .SYNOPSIS
    Lists the packages Silentwrap has made in an output folder.

    .DESCRIPTION
    Reads silentwrap.json in each direct subfolder of the output folder and
    returns one row per package: the app, the installer type, whether the
    last test passed, when it was tested, and the paths of the report and
    the .intunewin file. A folder without a readable silentwrap.json is
    skipped. The newest package comes first.

    .PARAMETER OutputPath
    The output folder given to Invoke-Silentwrap or New-SWPackage.
    #>
    [CmdletBinding()]
    [OutputType('Silentwrap.HistoryItem')]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$OutputPath
    )

    # PowerShell 7's ConvertFrom-Json turns ISO 8601 text into DateTime and 5.1
    # keeps it as text; both become the same UTC text here, which sorts correctly.
    function ConvertTo-SWIsoTime {
        param($Value)
        if ($null -eq $Value) {
            return ''
        }
        if ($Value -is [datetime]) {
            return $Value.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        }
        return [string]$Value
    }

    if (-not $OutputPath -or -not (Test-Path -LiteralPath $OutputPath -PathType Container)) {
        return
    }

    $items = foreach ($folder in Get-ChildItem -LiteralPath $OutputPath -Directory -ErrorAction SilentlyContinue) {
        $metadataPath = Join-Path -Path $folder.FullName -ChildPath 'silentwrap.json'
        if (-not (Test-Path -LiteralPath $metadataPath -PathType Leaf)) {
            continue
        }
        try {
            $metadata = Get-Content -LiteralPath $metadataPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        }
        catch {
            Write-Verbose "Skipping '$metadataPath', because it could not be read: $($_.Exception.Message)"
            continue
        }

        $tests = @(Get-SWPropertyValue $metadata 'Tests' | Where-Object { $null -ne $_ })
        $lastTest = $null
        if ($tests.Count -gt 0) {
            $lastTest = $tests[$tests.Count - 1]
        }
        $result = 'Not tested'
        $testedAt = ''
        if ($null -ne $lastTest) {
            $result = 'Failed'
            if (Get-SWPropertyValue $lastTest 'Passed') {
                $result = 'Passed'
            }
            $testedAt = ConvertTo-SWIsoTime (Get-SWPropertyValue $lastTest 'FinishedAt')
        }

        $intuneWinPath = ''
        $intuneWinName = Get-SWPropertyValue $metadata 'IntuneWin.FileName'
        if ($intuneWinName) {
            $candidate = Join-Path -Path (Join-Path -Path $folder.FullName -ChildPath 'Output') -ChildPath $intuneWinName
            if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                $intuneWinPath = $candidate
            }
        }
        $reportPath = Join-Path -Path $folder.FullName -ChildPath 'report.md'
        if (-not (Test-Path -LiteralPath $reportPath -PathType Leaf)) {
            $reportPath = ''
        }
        $sortKey = $testedAt
        if (-not $sortKey) {
            $sortKey = ConvertTo-SWIsoTime (Get-SWPropertyValue $metadata 'CreatedAt')
        }

        $item = New-Object -TypeName PSObject -Property ([ordered]@{
                AppName       = [string](Get-SWPropertyValue $metadata 'App.Name')
                AppVersion    = [string](Get-SWPropertyValue $metadata 'App.Version')
                InstallerType = [string](Get-SWPropertyValue $metadata 'Installer.InstallerType')
                Result        = $result
                TestedAt      = $testedAt
                CreatedAt     = ConvertTo-SWIsoTime (Get-SWPropertyValue $metadata 'CreatedAt')
                PackageRoot   = $folder.FullName
                ReportPath    = $reportPath
                IntuneWinPath = $intuneWinPath
                SortKey       = $sortKey
            })
        $item.PSObject.TypeNames.Insert(0, 'Silentwrap.HistoryItem')
        $item
    }
    # The dates are ISO 8601 in UTC, so they sort as text.
    @($items) | Sort-Object -Property SortKey -Descending
}
