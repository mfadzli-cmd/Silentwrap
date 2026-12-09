function ConvertTo-SWMarkerByte {
    <#
    .SYNOPSIS
    Turns a marker from the rules file into the bytes to search for.

    .PARAMETER Marker
    A marker hashtable with either Hex, or Text and Encoding (Ascii or Utf16).
    #>
    [CmdletBinding()]
    [OutputType([byte[]])]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Marker
    )

    if ($Marker.ContainsKey('Hex') -and $Marker.Hex) {
        $hex = [string]$Marker.Hex
        if ($hex.Length % 2 -ne 0 -or $hex -notmatch '^[0-9A-Fa-f]+$') {
            throw "Marker '$($Marker.Name)' has an invalid Hex value: '$hex'."
        }
        $bytes = New-Object -TypeName 'byte[]' -ArgumentList ($hex.Length / 2)
        for ($i = 0; $i -lt $bytes.Length; $i++) {
            $bytes[$i] = [System.Convert]::ToByte($hex.Substring($i * 2, 2), 16)
        }
        return , $bytes
    }

    if ($Marker.ContainsKey('Text') -and $Marker.Text) {
        $encoding = 'Ascii'
        if ($Marker.ContainsKey('Encoding') -and $Marker.Encoding) {
            $encoding = [string]$Marker.Encoding
        }
        switch ($encoding) {
            'Ascii' { return , [System.Text.Encoding]::ASCII.GetBytes([string]$Marker.Text) }
            'Utf16' { return , [System.Text.Encoding]::Unicode.GetBytes([string]$Marker.Text) }
            default { throw "Marker '$($Marker.Name)' has an unknown Encoding: '$encoding'." }
        }
    }

    throw "Marker '$($Marker.Name)' needs either Hex or Text."
}
