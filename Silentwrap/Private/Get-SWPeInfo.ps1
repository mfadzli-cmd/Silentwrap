function Get-SWPeInfo {
    <#
    .SYNOPSIS
    Reads the headers of a Windows executable (PE file).

    .DESCRIPTION
    Returns the target machine, the section table and where the overlay starts.
    The overlay is data appended after the last section. Most installer
    formats keep their payload there. A signature (certificate table) at the
    end of the file is not counted as overlay data.

    Returns $null when the file is not a valid PE file.

    .PARAMETER Path
    The file to read.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
    try {
        $reader = New-Object -TypeName System.IO.BinaryReader -ArgumentList $stream
        $fileLength = $stream.Length
        if ($fileLength -lt 64) {
            return $null
        }

        # DOS header: 'MZ', and the offset of the PE header at 0x3C.
        if ($reader.ReadUInt16() -ne 0x5A4D) {
            return $null
        }
        $stream.Position = 0x3C
        $peOffset = [long]$reader.ReadInt32()
        if ($peOffset -lt 64 -or ($peOffset + 24) -gt $fileLength) {
            return $null
        }

        # PE signature 'PE\0\0' and the COFF file header.
        $stream.Position = $peOffset
        if ($reader.ReadUInt32() -ne 0x00004550) {
            return $null
        }
        $machine = $reader.ReadUInt16()
        $sectionCount = [int]$reader.ReadUInt16()
        [void]$stream.Seek(12, [System.IO.SeekOrigin]::Current)
        $optionalHeaderSize = [int]$reader.ReadUInt16()
        [void]$reader.ReadUInt16()
        $optionalHeaderStart = $stream.Position

        if (($optionalHeaderStart + $optionalHeaderSize + (40 * $sectionCount)) -gt $fileLength) {
            return $null
        }

        # Optional header: PE32 or PE32+, and the certificate table entry.
        $is64Bit = $false
        $certificateOffset = [long]0
        $certificateSize = [long]0
        if ($optionalHeaderSize -ge 2) {
            $magic = $reader.ReadUInt16()
            $directoryStart = -1
            if ($magic -eq 0x10B) {
                $directoryStart = 96
            }
            elseif ($magic -eq 0x20B) {
                $directoryStart = 112
                $is64Bit = $true
            }

            # The certificate table is data directory 4. Its address is a file offset.
            if ($directoryStart -gt 0 -and $optionalHeaderSize -ge ($directoryStart + 40)) {
                $stream.Position = $optionalHeaderStart + $directoryStart - 4
                $directoryCount = $reader.ReadUInt32()
                if ($directoryCount -ge 5) {
                    $stream.Position = $optionalHeaderStart + $directoryStart + (4 * 8)
                    $certificateOffset = [long]$reader.ReadUInt32()
                    $certificateSize = [long]$reader.ReadUInt32()
                }
            }
        }

        # Section table, 40 bytes per section.
        $stream.Position = $optionalHeaderStart + $optionalHeaderSize
        $sections = New-Object -TypeName System.Collections.Generic.List[object]
        $imageEnd = [long]$stream.Position + (40 * $sectionCount)
        for ($i = 0; $i -lt $sectionCount; $i++) {
            $nameBytes = $reader.ReadBytes(8)
            $name = [System.Text.Encoding]::ASCII.GetString($nameBytes).TrimEnd([char]0)
            $virtualSize = [long]$reader.ReadUInt32()
            $virtualAddress = [long]$reader.ReadUInt32()
            $rawSize = [long]$reader.ReadUInt32()
            $rawOffset = [long]$reader.ReadUInt32()
            [void]$stream.Seek(16, [System.IO.SeekOrigin]::Current)

            $sections.Add([pscustomobject]@{
                    Name           = $name
                    VirtualSize    = $virtualSize
                    VirtualAddress = $virtualAddress
                    RawOffset      = $rawOffset
                    RawSize        = $rawSize
                })
            if ($rawSize -gt 0 -and ($rawOffset + $rawSize) -gt $imageEnd) {
                $imageEnd = $rawOffset + $rawSize
            }
        }

        # Overlay: anything after the last section, up to the signature if it is at the end.
        $overlayEnd = $fileLength
        if ($certificateSize -gt 0 -and $certificateOffset -ge $imageEnd -and $certificateOffset -lt $fileLength) {
            $overlayEnd = $certificateOffset
        }
        $overlayOffset = [long]-1
        $overlayLength = [long]0
        if ($imageEnd -lt $overlayEnd) {
            $overlayOffset = $imageEnd
            $overlayLength = $overlayEnd - $imageEnd
        }

        $architecture = switch ([int]$machine) {
            0x014C { 'x86' }
            0x8664 { 'x64' }
            0xAA64 { 'arm64' }
            0x01C4 { 'arm' }
            default { 'Unknown' }
        }

        return [pscustomobject]@{
            Machine           = [int]$machine
            Architecture      = $architecture
            Is64BitImage      = $is64Bit
            Sections          = $sections.ToArray()
            ImageEnd          = $imageEnd
            OverlayOffset     = $overlayOffset
            OverlayLength     = $overlayLength
            CertificateOffset = $certificateOffset
            CertificateSize   = $certificateSize
        }
    }
    finally {
        $stream.Dispose()
    }
}
