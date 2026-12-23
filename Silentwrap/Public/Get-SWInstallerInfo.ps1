function Get-SWInstallerInfo {
    <#
    .SYNOPSIS
    Works out how an installer was built and which silent switches it takes.

    .DESCRIPTION
    Reads an .msi or .exe installer and identifies its type: MSI, WiX Burn,
    NSIS, Inno Setup or InstallShield. The result lists the evidence for the
    answer (which markers were found and where), a confidence level, and the
    silent install and uninstall arguments that the installer's vendor
    documents.

    Silentwrap does not guess. If no known markers are found, the type is
    Unknown and no switches are returned.

    The switches are not proven yet at this point. Test-SWPackage proves them
    by installing and uninstalling the app in Windows Sandbox.

    MSI details (ProductCode, version, platform) are read with the Windows
    Installer API, so they are only available on Windows.

    .PARAMETER Path
    One or more .msi or .exe files. Accepts pipeline input, including the
    output of Get-ChildItem.

    .PARAMETER ScanLimit
    How many bytes from the start of an .exe to search for markers. The start
    of the appended installer data is always searched as well. The default is
    64 MB.

    .EXAMPLE
    Get-SWInstallerInfo -Path .\npp.8.9.Installer.x64.exe

    Shows the installer type, confidence and silent install arguments.

    .EXAMPLE
    Get-ChildItem -Path C:\Installers -File | Get-SWInstallerInfo | Format-Table FileName, InstallerType, Confidence, InstallArguments

    Checks every installer in a folder.

    .EXAMPLE
    (Get-SWInstallerInfo -Path .\setup.exe).Evidence

    Lists the markers that were found, with their file offsets.

    .OUTPUTS
    Silentwrap.InstallerInfo
    #>
    [CmdletBinding()]
    [OutputType('Silentwrap.InstallerInfo')]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('FullName')]
        [ValidateNotNullOrEmpty()]
        [string[]]$Path,

        [ValidateRange(1048576, 4294967296)]
        [long]$ScanLimit = 67108864
    )

    begin {
        $rules = @(Get-SWInstallerRule)
        $msiRule = $rules | Where-Object { $_.Id -eq 'Msi' }
        $exeRules = @($rules | Where-Object { $_.FileKind -eq 'Exe' })
        $rank = @{ High = 3; Medium = 2; Low = 1 }
    }

    process {
        foreach ($itemPath in $Path) {
            try {
                $file = Get-Item -LiteralPath $itemPath -ErrorAction Stop
            }
            catch {
                Write-Error -ErrorRecord $_
                continue
            }
            if ($file.PSIsContainer) {
                Write-Error -Message "'$itemPath' is a folder. Give the path of an .msi or .exe file." -Category InvalidArgument -TargetObject $itemPath
                continue
            }

            Write-Verbose "Reading '$($file.FullName)'."
            $info = [ordered]@{
                Path                  = $file.FullName
                FileName              = $file.Name
                FileSize              = $file.Length
                Sha256                = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
                InstallerType         = 'Unknown'
                InstallerTypeName     = 'Unknown'
                Confidence            = 'None'
                Architecture          = $null
                InstallerArchitecture = $null
                ProductName           = $null
                ProductVersion        = $null
                Publisher             = $null
                ProductCode           = $null
                UpgradeCode           = $null
                InstallArguments      = $null
                UninstallArguments    = $null
                Documentation         = $null
                Evidence              = @()
                Notes                 = @()
                Warnings              = @()
            }
            $evidence = New-Object -TypeName System.Collections.Generic.List[object]
            $notes = New-Object -TypeName System.Collections.Generic.List[string]
            $warnings = New-Object -TypeName System.Collections.Generic.List[string]
            $winner = $null
            $pe = $null

            # Read the first bytes to tell an MSI (compound file) from an executable.
            $header = New-Object -TypeName 'byte[]' -ArgumentList 8
            $stream = [System.IO.File]::Open($file.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
            try {
                $headerLength = $stream.Read($header, 0, 8)
            }
            finally {
                $stream.Dispose()
            }
            $msiMarker = @($msiRule.Markers | Where-Object { $_.Kind -eq 'FileHeader' })[0]
            $msiHeader = ConvertTo-SWMarkerByte -Marker $msiMarker
            $isCompoundFile = $headerLength -eq 8 -and [System.BitConverter]::ToString($header) -eq [System.BitConverter]::ToString($msiHeader)

            if ($isCompoundFile) {
                if ($file.Extension -ne '.msi') {
                    $warnings.Add("The file is a compound file but its extension is '$($file.Extension)', not '.msi'. It may be a patch (.msp), a transform (.mst) or an Office file. Silentwrap packages .msi and .exe installers.")
                }
                else {
                    $winner = $msiRule
                    $info.Confidence = $msiMarker.Confidence
                    $evidence.Add([pscustomobject]@{
                            InstallerType = 'Msi'
                            Marker        = $msiMarker.Name
                            Confidence    = $msiMarker.Confidence
                            Offset        = [long]0
                            Detail        = $null
                        })

                    if (Test-SWIsWindows) {
                        try {
                            $msi = Get-SWMsiInfo -Path $file.FullName
                            $info.ProductName = $msi.ProductName
                            $info.ProductVersion = $msi.ProductVersion
                            $info.Publisher = $msi.Manufacturer
                            $info.ProductCode = $msi.ProductCode
                            $info.UpgradeCode = $msi.UpgradeCode
                            $info.Architecture = $msi.Architecture
                            if ($msi.ProductCode) {
                                $info.Confidence = 'High'
                                $evidence.Add([pscustomobject]@{
                                        InstallerType = 'Msi'
                                        Marker        = 'ProductCode in the Property table'
                                        Confidence    = 'High'
                                        Offset        = $null
                                        Detail        = $msi.ProductCode
                                    })
                            }
                            else {
                                $warnings.Add('The MSI has no ProductCode in its Property table.')
                            }
                            if ($msi.ALLUSERS -ne '1' -or $msi.MSIINSTALLPERUSER -eq '1') {
                                $warnings.Add("ALLUSERS is '$($msi.ALLUSERS)' and MSIINSTALLPERUSER is '$($msi.MSIINSTALLPERUSER)', so this MSI may install per user. For a device install, pass ALLUSERS=1.")
                            }
                        }
                        catch {
                            $warnings.Add("Could not read the MSI tables: $($_.Exception.Message)")
                        }
                    }
                    else {
                        $warnings.Add('MSI details (ProductCode, version, platform) can only be read on Windows.')
                    }
                }
            }
            else {
                $pe = Get-SWPeInfo -Path $file.FullName
                if ($null -eq $pe) {
                    $warnings.Add('The file is not an MSI or a Windows executable.')
                }
                else {
                    $info.InstallerArchitecture = $pe.Architecture
                    $version = Get-SWVersionInfo -Path $file.FullName
                    $info.ProductName = $version.ProductName
                    if (-not $info.ProductName) {
                        $info.ProductName = $version.FileDescription
                    }
                    $productVersion = Resolve-SWProductVersion -VersionInfo $version
                    $info.ProductVersion = $productVersion.Version
                    if ($productVersion.Note) {
                        $notes.Add($productVersion.Note)
                    }
                    $info.Publisher = $version.CompanyName

                    $found = @(Find-SWInstallerMarker -Path $file.FullName -PeInfo $pe -Rule $exeRules -ScanLimit $ScanLimit)
                    foreach ($item in $found) {
                        $evidence.Add($item)
                    }

                    # Highest confidence wins; on a tie the type listed first in the rules wins.
                    $bestRank = 0
                    foreach ($typeRule in $exeRules) {
                        foreach ($item in ($found | Where-Object { $_.InstallerType -eq $typeRule.Id })) {
                            if ($rank[$item.Confidence] -gt $bestRank) {
                                $bestRank = $rank[$item.Confidence]
                                $winner = $typeRule
                                $info.Confidence = $item.Confidence
                            }
                        }
                    }

                    if ($null -eq $winner) {
                        $warnings.Add('No known installer markers were found. Silentwrap does not guess switches for an unknown installer.')
                    }
                    else {
                        $others = @($found | Where-Object { $_.InstallerType -ne $winner.Id } | ForEach-Object { $_.InstallerType } | Select-Object -Unique)
                        if ($others.Count -gt 0) {
                            $notes.Add("Markers of other types were also found: $($others -join ', '). See Evidence.")
                        }
                    }
                }
            }

            if ($null -ne $winner) {
                $info.InstallerType = $winner.Id
                $info.InstallerTypeName = $winner.DisplayName
                $info.InstallArguments = $winner.InstallArguments
                $info.UninstallArguments = $winner.UninstallArguments
                $info.Documentation = $winner.Documentation
                foreach ($note in $winner.Notes) {
                    $notes.Add($note)
                }
            }
            if ($null -ne $pe -and -not $info.ProductVersion) {
                # Many NSIS installers (VLC, for one) have no version resource,
                # but their file name holds the version: vlc-3.0.24-win64.exe.
                $fromName = Get-SWFileNameVersion -FileName $file.Name
                if ($null -ne $fromName) {
                    $info.ProductVersion = $fromName.Version
                    $notes.Add("The installer has no version of its own, so Silentwrap took $($fromName.Version) from the file name. Check it before you package.")
                    if (-not $info.ProductName -and $fromName.Name) {
                        $info.ProductName = $fromName.Name
                    }
                }
            }
            if (-not $info.ProductName) {
                $info.ProductName = [System.IO.Path]::GetFileNameWithoutExtension($file.Name)
            }

            $info.Evidence = $evidence.ToArray()
            $info.Notes = $notes.ToArray()
            $info.Warnings = $warnings.ToArray()
            foreach ($warning in $warnings) {
                Write-Verbose "Warning for '$($file.Name)': $warning"
            }

            $output = New-Object -TypeName PSObject -Property $info
            $output.PSObject.TypeNames.Insert(0, 'Silentwrap.InstallerInfo')
            $output
        }
    }
}
