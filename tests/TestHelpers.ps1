# Helpers that build small test files during the test run.
#
# Silentwrap does not commit third-party installers. Instead these helpers write
# minimal PE files with the same structures and markers that real installers
# have, so the detection logic can be tested on any platform. Tests against real
# installers are in tests/Integration and download pinned files.

function New-SWTestPeFile {
    <#
    .SYNOPSIS
    Writes a minimal PE file with the given sections, overlay and signature block.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        # Each section is @{ Name = '.text'; Data = [byte[]] }.
        [hashtable[]]$Section = @(@{ Name = '.text'; Data = [byte[]](0x90, 0x90, 0xC3) }),

        [byte[]]$Overlay = @(),

        [int]$CertificateSize = 0,

        [ValidateSet(0x014C, 0x8664, 0xAA64)]
        [int]$Machine = 0x014C,

        [switch]$Pe32Plus
    )

    $fileAlignment = 0x200
    $headersSize = 0x400
    $peOffset = 0x80
    $optionalHeaderSize = 224
    $directoryStart = 96
    $magic = 0x10B
    if ($Pe32Plus) {
        $optionalHeaderSize = 240
        $directoryStart = 112
        $magic = 0x20B
    }

    # Lay out the section data after the headers.
    $layout = @()
    $position = $headersSize
    foreach ($item in $Section) {
        $data = [byte[]]$item.Data
        $rawSize = [int]([System.Math]::Ceiling($data.Length / $fileAlignment) * $fileAlignment)
        $layout += , @{ Name = $item.Name; Data = $data; Offset = $position; RawSize = $rawSize }
        $position += $rawSize
    }
    $overlayOffset = $position
    $certificateOffset = $overlayOffset + $Overlay.Length

    $memory = New-Object -TypeName System.IO.MemoryStream
    $writer = New-Object -TypeName System.IO.BinaryWriter -ArgumentList $memory
    try {
        # DOS header.
        $writer.Write([uint16]0x5A4D)
        $memory.Position = 0x3C
        $writer.Write([int32]$peOffset)

        # PE signature and COFF header.
        $memory.Position = $peOffset
        $writer.Write([uint32]0x00004550)
        $writer.Write([uint16]$Machine)
        $writer.Write([uint16]$layout.Count)
        $writer.Write([uint32]0)
        $writer.Write([uint32]0)
        $writer.Write([uint32]0)
        $writer.Write([uint16]$optionalHeaderSize)
        $writer.Write([uint16]0x0102)

        # Optional header: magic, the number of data directories and the certificate table.
        $optionalHeaderStart = $memory.Position
        $writer.Write([uint16]$magic)
        $memory.Position = $optionalHeaderStart + $directoryStart - 4
        $writer.Write([uint32]16)
        if ($CertificateSize -gt 0) {
            $memory.Position = $optionalHeaderStart + $directoryStart + (4 * 8)
            $writer.Write([uint32]$certificateOffset)
            $writer.Write([uint32]$CertificateSize)
        }

        # Section table.
        $memory.Position = $optionalHeaderStart + $optionalHeaderSize
        $virtualAddress = 0x1000
        foreach ($item in $layout) {
            $nameBytes = New-Object -TypeName 'byte[]' -ArgumentList 8
            $ascii = [System.Text.Encoding]::ASCII.GetBytes($item.Name)
            [System.Array]::Copy($ascii, $nameBytes, [System.Math]::Min(8, $ascii.Length))
            $writer.Write($nameBytes)
            $writer.Write([uint32]$item.Data.Length)
            $writer.Write([uint32]$virtualAddress)
            $writer.Write([uint32]$item.RawSize)
            $writer.Write([uint32]$item.Offset)
            $writer.Write((New-Object -TypeName 'byte[]' -ArgumentList 16))
            $virtualAddress += 0x1000
        }

        # Section data, overlay and signature block.
        foreach ($item in $layout) {
            $memory.Position = $item.Offset
            $writer.Write($item.Data)
        }
        $memory.Position = $overlayOffset
        if ($memory.Length -lt $overlayOffset) {
            $memory.SetLength($overlayOffset)
        }
        if ($Overlay.Length -gt 0) {
            $writer.Write($Overlay)
        }
        if ($CertificateSize -gt 0) {
            $writer.Write((New-Object -TypeName 'byte[]' -ArgumentList $CertificateSize))
        }
        $writer.Flush()
        [System.IO.File]::WriteAllBytes($Path, $memory.ToArray())
    }
    finally {
        $writer.Dispose()
    }

    return Get-Item -LiteralPath $Path
}

function Join-SWTestByte {
    <#
    .SYNOPSIS
    Joins byte arrays, hex strings and ASCII text into one byte array.
    #>
    [CmdletBinding()]
    param(
        [Parameter(ValueFromRemainingArguments)]
        [object[]]$Part
    )

    $list = New-Object -TypeName System.Collections.Generic.List[byte]
    foreach ($item in $Part) {
        if ($item -is [byte[]]) {
            $list.AddRange($item)
        }
        elseif ($item -is [byte]) {
            $list.Add($item)
        }
        elseif ($item -is [string] -and $item.StartsWith('hex:')) {
            $hex = $item.Substring(4)
            for ($i = 0; $i -lt $hex.Length; $i += 2) {
                $list.Add([System.Convert]::ToByte($hex.Substring($i, 2), 16))
            }
        }
        elseif ($item -is [string] -and $item.StartsWith('utf16:')) {
            $list.AddRange([System.Text.Encoding]::Unicode.GetBytes($item.Substring(6)))
        }
        else {
            $list.AddRange([System.Text.Encoding]::ASCII.GetBytes([string]$item))
        }
    }
    return , $list.ToArray()
}

function New-SWTestInstaller {
    <#
    .SYNOPSIS
    Writes a small file that carries the markers of one installer type.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('Nsis', 'InnoSetup', 'InnoSetupLoader', 'WixBurn', 'SevenZip', 'InstallShield', 'PlainExe', 'Msi', 'CompoundNotMsi', 'Text')]
        [string]$Kind,

        [Parameter(Mandatory)]
        [string]$Directory
    )

    $filler = New-Object -TypeName 'byte[]' -ArgumentList 2048
    switch ($Kind) {
        'Nsis' {
            # NSIS first header: flags, 0xDEADBEEF, 'NullsoftInst'.
            $overlay = Join-SWTestByte 'hex:00000000' 'hex:EFBEADDE' 'NullsoftInst' $filler
            $rsrc = Join-SWTestByte '<assemblyIdentity name="Nullsoft.NSIS.exehead" />'
            return New-SWTestPeFile -Path (Join-Path $Directory 'nsis-setup.exe') -Section @(
                @{ Name = '.text'; Data = $filler }
                @{ Name = '.rsrc'; Data = $rsrc }
            ) -Overlay $overlay -CertificateSize 512
        }
        'InnoSetup' {
            $overlay = Join-SWTestByte $filler 'Inno Setup Setup Data (6.2.2)' 'hex:00' $filler
            $rsrc = Join-SWTestByte 'utf16:This installation was built with Inno Setup.'
            return New-SWTestPeFile -Path (Join-Path $Directory 'inno-setup.exe') -Section @(
                @{ Name = 'CODE'; Data = $filler }
                @{ Name = '.rsrc'; Data = $rsrc }
            ) -Overlay $overlay
        }
        'InnoSetupLoader' {
            $data = Join-SWTestByte $filler 'hex:72446C507453CDE6D77B0B2A' $filler
            return New-SWTestPeFile -Path (Join-Path $Directory 'inno-loader.exe') -Section @(
                @{ Name = '.rsrc'; Data = $data }
            )
        }
        'WixBurn' {
            return New-SWTestPeFile -Path (Join-Path $Directory 'burn-bundle.exe') -Section @(
                @{ Name = '.text'; Data = $filler }
                @{ Name = '.wixburn'; Data = (Join-SWTestByte 'hex:00C0FFEE' $filler) }
            ) -Overlay $filler -Machine 0x8664 -Pe32Plus
        }
        'SevenZip' {
            # Version info of 7-Zip's installer, then the appended 7z archive.
            $rsrc = Join-SWTestByte 'utf16:7-Zip Installer' 'hex:0000' 'utf16:7zipInstall.exe'
            return New-SWTestPeFile -Path (Join-Path $Directory '7z-setup.exe') -Section @(
                @{ Name = '.text'; Data = $filler }
                @{ Name = '.rsrc'; Data = $rsrc }
            ) -Overlay (Join-SWTestByte 'hex:377ABCAF271C' $filler)
        }
        'InstallShield' {
            $rsrc = Join-SWTestByte 'utf16:InstallShield (R) Setup Launcher'
            return New-SWTestPeFile -Path (Join-Path $Directory 'installshield-setup.exe') -Section @(
                @{ Name = '.text'; Data = $filler }
                @{ Name = '.rsrc'; Data = $rsrc }
            )
        }
        'PlainExe' {
            return New-SWTestPeFile -Path (Join-Path $Directory 'plain.exe')
        }
        'Msi' {
            $path = Join-Path $Directory 'product.msi'
            [System.IO.File]::WriteAllBytes($path, (Join-SWTestByte 'hex:D0CF11E0A1B11AE1' $filler))
            return Get-Item -LiteralPath $path
        }
        'CompoundNotMsi' {
            $path = Join-Path $Directory 'document.doc'
            [System.IO.File]::WriteAllBytes($path, (Join-SWTestByte 'hex:D0CF11E0A1B11AE1' $filler))
            return Get-Item -LiteralPath $path
        }
        'Text' {
            $path = Join-Path $Directory 'readme.txt'
            [System.IO.File]::WriteAllText($path, 'This is not an installer.')
            return Get-Item -LiteralPath $path
        }
    }
}

function New-SWTestMsiDatabase {
    <#
    .SYNOPSIS
    Creates a real (but empty) MSI database with a Property table. Windows only.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [hashtable]$Property,

        [string]$Template = 'x64;1033'
    )

    function Invoke-Com($Object, $Name, $Type, $Arguments) {
        $flags = [System.Reflection.BindingFlags]$Type
        return $Object.GetType().InvokeMember($Name, $flags, $null, $Object, $Arguments)
    }

    $installer = New-Object -ComObject WindowsInstaller.Installer
    # Mode 3 is msiOpenDatabaseModeCreate.
    $database = Invoke-Com $installer 'OpenDatabase' 'InvokeMethod' @($Path, 3)
    $statements = @('CREATE TABLE `Property` (`Property` CHAR(72) NOT NULL, `Value` LONGCHAR NOT NULL LOCALIZABLE PRIMARY KEY `Property`)')
    foreach ($name in $Property.Keys) {
        $statements += "INSERT INTO ``Property`` (``Property``, ``Value``) VALUES ('$name', '$($Property[$name])')"
    }
    foreach ($sql in $statements) {
        $view = Invoke-Com $database 'OpenView' 'InvokeMethod' @($sql)
        [void](Invoke-Com $view 'Execute' 'InvokeMethod' @())
        [void](Invoke-Com $view 'Close' 'InvokeMethod' @())
        [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($view)
    }
    $summary = Invoke-Com $database 'SummaryInformation' 'GetProperty' @(4)
    [void](Invoke-Com $summary 'Property' 'SetProperty' @(7, $Template))
    [void](Invoke-Com $summary 'Persist' 'InvokeMethod' @())
    [void](Invoke-Com $database 'Commit' 'InvokeMethod' @())
    foreach ($comObject in @($summary, $database, $installer)) {
        [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($comObject)
    }
    return Get-Item -LiteralPath $Path
}

function New-SWTestPsadtTemplate {
    <#
    .SYNOPSIS
    Writes a small stand-in for a PSADT v4 package folder.

    .DESCRIPTION
    Written for these tests, not copied from PSADT. It has only what
    Silentwrap edits: the $adtSession hashtable, the three deployment
    functions with their task comments, a sample end-of-install prompt and a
    signature block. Unit tests use it so they run without PSADT; the
    integration tests use the real template.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Destination,

        [Parameter(Mandatory)]
        [string]$Name,

        [switch]$WithoutRepairAnchor
    )

    $repairAnchor = '## <Perform Repair tasks here>'
    if ($WithoutRepairAnchor) {
        $repairAnchor = '## (no task comment here)'
    }

    $lines = @(
        '[CmdletBinding()]'
        'param([string]$DeploymentType, [string]$DeployMode)'
        ''
        '$adtSession = @{'
        "    AppVendor = ''"
        "    AppName = ''"
        "    AppVersion = ''"
        "    AppArch = ''"
        "    AppScriptVersion = '1.0.0'"
        "    AppScriptDate = '2000-12-31'"
        "    AppScriptAuthor = '<author name>'"
        '    DeployAppScriptFriendlyName = $MyInvocation.MyCommand.Name'
        '}'
        ''
        'function Install-ADTDeployment'
        '{'
        '    ## <Perform Pre-Installation tasks here>'
        ''
        '    ## <Perform Installation tasks here>'
        ''
        '    if (!$adtSession.UseDefaultMsi)'
        '    {'
        "        Show-ADTInstallationPrompt -Message 'You can customize text to appear at the end of an install.'"
        '    }'
        '}'
        ''
        'function Uninstall-ADTDeployment'
        '{'
        '    ## <Perform Uninstallation tasks here>'
        '}'
        ''
        'function Repair-ADTDeployment'
        '{'
        "    $repairAnchor"
        '}'
        ''
        '# SIG # Begin signature block'
        '# MIIFakeSignatureLine'
        '# SIG # End signature block'
    )

    $path = Join-Path -Path $Destination -ChildPath $Name
    New-Item -ItemType Directory -Path (Join-Path $path 'Files') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $path 'SupportFiles') -Force | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $path 'Files/Add Setup Files Here.txt'), '')
    [System.IO.File]::WriteAllText((Join-Path $path 'Invoke-AppDeployToolkit.ps1'), ($lines -join "`r`n") + "`r`n", (New-Object System.Text.UTF8Encoding $true))
    return $path
}

function Get-SWTestSessionValue {
    <#
    .SYNOPSIS
    Reads the constant values of the $adtSession hashtable in a script.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$ScriptText
    )

    $ast = [System.Management.Automation.Language.Parser]::ParseInput($ScriptText, [ref]$null, [ref]$null)
    $assignment = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$adtSession' }, $false)
    $values = @{}
    foreach ($pair in $assignment.Right.Expression.KeyValuePairs) {
        try {
            $values[$pair.Item1.Value] = $pair.Item2.PipelineElements[0].Expression.SafeGetValue()
        }
        catch {
            $values[$pair.Item1.Value] = '<not a constant>'
        }
    }
    return $values
}

function Get-SWTestCommandCall {
    <#
    .SYNOPSIS
    Lists the commands called inside a function of a script, with their arguments as text.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$ScriptText,

        [string]$FunctionName
    )

    $ast = [System.Management.Automation.Language.Parser]::ParseInput($ScriptText, [ref]$null, [ref]$null)
    $scope = $ast
    if ($FunctionName) {
        $scope = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $FunctionName }, $true)
    }
    return @($scope.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) | ForEach-Object {
            [pscustomobject]@{ Name = $_.GetCommandName(); Text = $_.Extent.Text; Ast = $_ }
        })
}

function New-SWTestRunResult {
    <#
    .SYNOPSIS
    Returns an object shaped like the harness's result.json, for mocked test runs.
    #>
    [CmdletBinding()]
    param(
        [string]$Mode = 'Test',
        [bool]$Passed = $true,
        [string]$ObservedName,
        $DetectedAfterUninstall = $false,
        $Rule = $null,
        [string[]]$Failures = @(),
        [string]$DisplayVersion = '1.0',
        [string]$Publisher,
        $UninstallNameCorrection = $null,
        [string]$RunPath = (Join-Path ([System.IO.Path]::GetTempPath()) ('silentwrap-run-' + [guid]::NewGuid().ToString('N')))
    )

    $observed = $null
    if ($ObservedName) {
        $observed = [pscustomobject]@{ KeyName = $ObservedName; DisplayName = $ObservedName; DisplayVersion = $DisplayVersion; Publisher = $Publisher; Hive = 'HKLM'; View = '64' }
        if (-not $Rule) {
            $Rule = [pscustomobject]@{ Type = 'Registry'; Hive = 'HKEY_LOCAL_MACHINE'; KeyPath = "SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$ObservedName"; Check32BitOn64System = $false; ValueName = 'DisplayVersion'; Operator = 'VersionGreaterThanOrEqual'; Value = $DisplayVersion }
        }
    }
    [pscustomobject]@{
        Mode                   = $Mode
        Passed                 = $Passed
        Install                = [pscustomobject]@{ Command = 'Invoke-AppDeployToolkit.exe -DeploymentType Install -DeployMode Silent'; ExitCode = 0; Outcome = 'Success'; DurationSeconds = 12.5 }
        Uninstall              = [pscustomobject]@{ Command = 'Invoke-AppDeployToolkit.exe -DeploymentType Uninstall -DeployMode Silent'; ExitCode = 0; Outcome = 'Success'; DurationSeconds = 4.1 }
        DetectionRule          = $Rule
        DetectedAfterInstall   = $true
        DetectedAfterUninstall = $DetectedAfterUninstall
        ObservedApp            = $observed
        UninstallNameCorrection = $UninstallNameCorrection
        Leftovers              = @()
        Failures               = $Failures
        OSVersion              = 'Microsoft Windows NT 10.0.26100.0'
        PowerShellVersion      = '5.1.26100.1'
        IsElevated             = $true
        RunPath                = $RunPath
        TestHost               = 'Sandbox'
    }
}

function Get-SWTestRenamedScriptHash {
    <#
    .SYNOPSIS
    Returns the SHA256 that the harness reports after renaming the uninstall in a package script.

    .DESCRIPTION
    Applies the module's own rename to the script text and hashes it as UTF-8
    with a byte order mark, the way the harness writes it.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$ScriptPath,

        [Parameter(Mandatory)]
        [string]$DisplayName
    )

    $text = [System.IO.File]::ReadAllText($ScriptPath)
    $renamed = & (Get-Module -Name Silentwrap) { param($Text, $Name) ConvertTo-SWRenamedUninstall -ScriptText $Text -DisplayName $Name } $text $DisplayName
    $encoding = New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $true
    $bytes = [byte[]]($encoding.GetPreamble() + $encoding.GetBytes($renamed))
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        return ([System.BitConverter]::ToString($sha.ComputeHash($bytes)) -replace '-', '')
    }
    finally {
        $sha.Dispose()
    }
}
