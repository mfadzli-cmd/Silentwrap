function Read-SWTextAt {
    <#
    .SYNOPSIS
    Reads the printable text that starts at an offset, for evidence in results.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [long]$Offset,

        [ValidateSet('Ascii', 'Utf16')]
        [string]$Encoding = 'Ascii',

        [ValidateRange(1, 1024)]
        [int]$MaxChars = 80
    )

    $byteCount = $MaxChars
    if ($Encoding -eq 'Utf16') {
        $byteCount = $MaxChars * 2
    }

    $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
    try {
        $stream.Position = $Offset
        $buffer = New-Object -TypeName 'byte[]' -ArgumentList $byteCount
        $read = $stream.Read($buffer, 0, $byteCount)
    }
    finally {
        $stream.Dispose()
    }

    if ($Encoding -eq 'Utf16') {
        $text = [System.Text.Encoding]::Unicode.GetString($buffer, 0, $read - ($read % 2))
    }
    else {
        $text = [System.Text.Encoding]::ASCII.GetString($buffer, 0, $read)
    }

    $builder = New-Object -TypeName System.Text.StringBuilder
    foreach ($character in $text.ToCharArray()) {
        if ([int]$character -lt 0x20 -or [int]$character -gt 0x7E) {
            break
        }
        [void]$builder.Append($character)
    }
    return $builder.ToString()
}

function Find-SWInstallerMarker {
    <#
    .SYNOPSIS
    Looks for the markers of every executable installer type in a PE file.

    .DESCRIPTION
    Checks section names from the PE header, then searches the file for the
    byte markers in the rules. The search covers the start of the file up to
    ScanLimit and, when the overlay starts beyond that, the first part of the
    overlay, where installer formats keep their headers.

    .PARAMETER Path
    The executable to search.

    .PARAMETER PeInfo
    The result of Get-SWPeInfo for the file.

    .PARAMETER Rule
    The installer type rules to check.

    .PARAMETER ScanLimit
    How many bytes from the start of the file to search.

    .PARAMETER OverlayScanLength
    How many bytes from the start of the overlay to search when the overlay
    starts beyond ScanLimit.

    .OUTPUTS
    One object per marker found.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [pscustomobject]$PeInfo,

        [Parameter(Mandatory)]
        [hashtable[]]$Rule,

        [Parameter(Mandatory)]
        [long]$ScanLimit,

        [long]$OverlayScanLength = 4194304
    )

    $markerMatches = New-Object -TypeName System.Collections.Generic.List[object]
    $patterns = @{}
    $markerByKey = @{}

    foreach ($typeRule in $Rule) {
        foreach ($marker in $typeRule.Markers) {
            switch ($marker.Kind) {
                'PeSection' {
                    # No Select-Object -First here: in Windows PowerShell 5.1 it leaks a
                    # StopUpstreamCommandsException into the caller's -ErrorVariable.
                    $sections = @($PeInfo.Sections | Where-Object { $_.Name -eq $marker.Value })
                    if ($sections.Count -gt 0) {
                        $section = $sections[0]
                        $markerMatches.Add([pscustomobject]@{
                                InstallerType = $typeRule.Id
                                Marker        = $marker.Name
                                Confidence    = $marker.Confidence
                                Offset        = $section.RawOffset
                                Detail        = "PE section '$($section.Name)'"
                            })
                    }
                }
                'Bytes' {
                    $key = '{0}|{1}' -f $typeRule.Id, $marker.Name
                    $patterns[$key] = ConvertTo-SWMarkerByte -Marker $marker
                    $markerByKey[$key] = @{ Type = $typeRule.Id; Marker = $marker }
                }
            }
        }
    }

    $found = @{}
    if ($patterns.Count -gt 0) {
        $found = Find-SWFileMarker -Path $Path -Pattern $patterns -Offset 0 -Length $ScanLimit

        if ($PeInfo.OverlayOffset -ge $ScanLimit -and $found.Count -lt $patterns.Count) {
            $remaining = @{}
            foreach ($key in $patterns.Keys) {
                if (-not $found.ContainsKey($key)) {
                    $remaining[$key] = $patterns[$key]
                }
            }
            $length = [System.Math]::Min($PeInfo.OverlayLength, $OverlayScanLength)
            $overlayFound = Find-SWFileMarker -Path $Path -Pattern $remaining -Offset $PeInfo.OverlayOffset -Length $length
            foreach ($key in $overlayFound.Keys) {
                $found[$key] = $overlayFound[$key]
            }
        }
    }

    foreach ($key in $found.Keys) {
        $entry = $markerByKey[$key]
        $marker = $entry.Marker
        $detail = $null
        if ($marker.ContainsKey('Text') -and $marker.Text) {
            $encoding = 'Ascii'
            if ($marker.ContainsKey('Encoding') -and $marker.Encoding) {
                $encoding = $marker.Encoding
            }
            $detail = Read-SWTextAt -Path $Path -Offset $found[$key] -Encoding $encoding
        }
        $markerMatches.Add([pscustomobject]@{
                InstallerType = $entry.Type
                Marker        = $marker.Name
                Confidence    = $marker.Confidence
                Offset        = [long]$found[$key]
                Detail        = $detail
            })
    }

    return $markerMatches.ToArray() | Sort-Object -Property Offset
}
