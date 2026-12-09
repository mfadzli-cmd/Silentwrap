function Find-SWFileMarker {
    <#
    .SYNOPSIS
    Finds the first offset of each byte pattern in part of a file.

    .DESCRIPTION
    Reads the file in chunks, so large installers are never loaded into memory.
    Each chunk is mapped to a string with the Latin-1 encoding, which maps every
    byte to exactly one character, so String.IndexOf can do the search quickly
    in both Windows PowerShell 5.1 and PowerShell 7. The end of each chunk is
    carried into the next one, so a pattern that crosses a chunk boundary is
    still found.

    .PARAMETER Path
    The file to search.

    .PARAMETER Pattern
    A hashtable of name to byte array.

    .PARAMETER Offset
    Where to start searching.

    .PARAMETER Length
    How many bytes to search. -1 searches to the end of the file.

    .PARAMETER BufferSize
    The chunk size in bytes.

    .OUTPUTS
    A hashtable of name to file offset, for the patterns that were found.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [hashtable]$Pattern,

        [ValidateRange(0, [long]::MaxValue)]
        [long]$Offset = 0,

        [long]$Length = -1,

        [ValidateRange(16, 67108864)]
        [int]$BufferSize = 1048576
    )

    $latin1 = [System.Text.Encoding]::GetEncoding(28591)
    $pending = @{}
    $longest = 0
    foreach ($name in $Pattern.Keys) {
        $bytes = [byte[]]$Pattern[$name]
        if ($null -eq $bytes -or $bytes.Length -eq 0) {
            throw "Pattern '$name' is empty."
        }
        if ($bytes.Length -gt $BufferSize) {
            throw "Pattern '$name' is longer than the buffer size."
        }
        $pending[$name] = $latin1.GetString($bytes)
        if ($bytes.Length -gt $longest) {
            $longest = $bytes.Length
        }
    }

    $found = @{}
    $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
    try {
        $end = $stream.Length
        if ($Length -ge 0) {
            $end = [System.Math]::Min($stream.Length, $Offset + $Length)
        }
        if ($Offset -ge $end) {
            return $found
        }

        $stream.Position = $Offset
        $buffer = New-Object -TypeName 'byte[]' -ArgumentList $BufferSize
        $carry = ''
        $textStart = $Offset

        while ($pending.Count -gt 0 -and $stream.Position -lt $end) {
            $toRead = [int][System.Math]::Min([long]$BufferSize, $end - $stream.Position)
            $read = $stream.Read($buffer, 0, $toRead)
            if ($read -le 0) {
                break
            }

            $text = $carry + $latin1.GetString($buffer, 0, $read)
            foreach ($name in @($pending.Keys)) {
                $index = $text.IndexOf($pending[$name], [System.StringComparison]::Ordinal)
                if ($index -ge 0) {
                    $found[$name] = $textStart + $index
                    $pending.Remove($name)
                }
            }

            $keep = [System.Math]::Min($longest - 1, $text.Length)
            $textStart = $textStart + $text.Length - $keep
            $carry = $text.Substring($text.Length - $keep)
        }
    }
    finally {
        $stream.Dispose()
    }

    return $found
}
