<#
.SYNOPSIS
Proves the packages the Rust version makes, on a throwaway Windows machine.

.DESCRIPTION
For every app in catalog/catalog.json:

1. makes the Intune, SCCM and plain folder packages with silentwrap.exe
2. decrypts the .intunewin with .NET, and has silentwrap.exe read one made by
   Microsoft's own tool from the same files
3. runs the SCCM script against stand-ins for Configuration Manager's commands
4. installs an older version first when there is one in $OlderInstaller, then
   runs install.cmd and uninstall.cmd the way Intune does (from a 32-bit
   process) and checks the detection and requirement rules at each step

This installs software on the machine, so it only runs where
SILENTWRAP_DISPOSABLE_MACHINE is 1.

.PARAMETER Silentwrap
The silentwrap.exe to test.
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'The stand-ins for Configuration Manager run in a shell of their own and share what they were called with.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'The stand-ins only need the parameter names.')]
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$Silentwrap
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

if ($env:SILENTWRAP_DISPOSABLE_MACHINE -ne '1') {
    throw 'This installs and uninstalls software. Set SILENTWRAP_DISPOSABLE_MACHINE=1 on a throwaway machine to run it.'
}

# An older version of an app, to prove that the package patches it.
$OlderInstaller = @{
    'notepad-plus-plus' = @{
        Url       = 'https://github.com/notepad-plus-plus/notepad-plus-plus/releases/download/v8.9.9/npp.8.9.9.Installer.x64.exe'
        Sha256    = 'A18CFB33D616C8EECDA0059604D40BDB9D607FBC4EDE857C8BE6E41986464367'
        Arguments = '/S'
    }
}

$repository = Split-Path -Path $PSScriptRoot -Parent
$Silentwrap = (Resolve-Path -LiteralPath $Silentwrap).Path
$work = Join-Path ([System.IO.Path]::GetTempPath()) ('silentwrap-rust-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw "FAILED: $Message" }
    Write-Output "  ok  $Message"
}

function Invoke-Silentwrap {
    # A native command's error stream must not stop the script by itself.
    $ErrorActionPreference = 'Continue'
    & $Silentwrap @args 2>&1 | ForEach-Object { Write-Verbose "$_" -Verbose }
    if ($LASTEXITCODE -ne 0) { throw "silentwrap $args ended with exit code $LASTEXITCODE" }
}

function Get-FolderHash {
    param([string]$Path)
    Get-ChildItem -LiteralPath $Path -File | Sort-Object Name | ForEach-Object {
        '{0} {1}' -f $_.Name, (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash
    }
}

function Get-InstalledVersion {
    param($App)
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', 'Registry64')
    try {
        $key = $base.OpenSubKey($App.registry.key)
        if (-not $key) { return $null }
        try { [version]$key.GetValue($App.registry.version_value) } finally { $key.Dispose() }
    }
    finally { $base.Dispose() }
}

function Invoke-LikeIntune {
    # Intune's agent is a 32-bit process, so its commands start in the 32-bit cmd.exe.
    param([string]$Folder, [string]$Command)
    $run = @{
        FilePath         = "$env:windir\SysWOW64\cmd.exe"
        ArgumentList     = '/c', $Command
        WorkingDirectory = $Folder
        PassThru         = $true
        WindowStyle      = 'Hidden'
    }
    $process = Start-Process @run
    $null = $process.Handle # Keeps the exit code readable.
    if (-not $process.WaitForExit(300000)) {
        $process.Kill()
        throw "$Command didn't finish in 5 minutes"
    }
    $process.ExitCode
}

function Read-ZipEntry {
    param([System.IO.Compression.ZipArchive]$Zip, [string]$Name)
    $entry = $Zip.GetEntry($Name)
    if (-not $entry) { throw "The package has no $Name" }
    $stream = $entry.Open()
    $memory = [System.IO.MemoryStream]::new()
    try { $stream.CopyTo($memory) } finally { $stream.Dispose() }
    , $memory.ToArray()
}

function Expand-WithDotNet {
    # Decrypts an .intunewin without any Silentwrap code. Returns the Detection.xml.
    param([string]$Package, [string]$Destination)
    $zip = [System.IO.Compression.ZipFile]::OpenRead($Package)
    try {
        $xml = [xml][System.Text.Encoding]::UTF8.GetString((Read-ZipEntry $zip 'IntuneWinPackage/Metadata/Detection.xml'))
        $sealed = Read-ZipEntry $zip 'IntuneWinPackage/Contents/IntunePackage.intunewin'
    }
    finally { $zip.Dispose() }

    $info = $xml.ApplicationInfo.EncryptionInfo
    $hmac = [System.Security.Cryptography.HMACSHA256]::new([Convert]::FromBase64String($info.MacKey))
    $mac = [Convert]::ToBase64String($hmac.ComputeHash($sealed, 32, $sealed.Length - 32))
    if ($mac -ne $info.Mac -or $mac -ne [Convert]::ToBase64String($sealed, 0, 32)) { throw 'The HMAC is wrong' }

    $aes = [System.Security.Cryptography.Aes]::Create()
    $aes.Key = [Convert]::FromBase64String($info.EncryptionKey)
    $aes.IV = [Convert]::FromBase64String($info.InitializationVector)
    $plain = $aes.CreateDecryptor().TransformFinalBlock($sealed, 48, $sealed.Length - 48)
    if ($plain.Length -ne [long]$xml.ApplicationInfo.UnencryptedContentSize) { throw 'The size is wrong' }
    $digest = [Convert]::ToBase64String([System.Security.Cryptography.SHA256]::Create().ComputeHash($plain))
    if ($digest -ne $info.FileDigest) { throw 'The file digest is wrong' }

    $inner = "$Destination.zip"
    [System.IO.File]::WriteAllBytes($inner, $plain)
    [System.IO.Compression.ZipFile]::ExtractToDirectory($inner, $Destination)
    $xml
}

function Get-ElementName {
    param([System.Xml.XmlNode]$Node)
    $Node.Name
    foreach ($child in $Node.ChildNodes) {
        if ($child.NodeType -eq 'Element') { Get-ElementName $child }
    }
}

function Get-MicrosoftTool {
    $pin = (Import-PowerShellDataFile (Join-Path $repository 'Silentwrap/Data/Dependencies.psd1')).IntuneWinAppUtil
    $path = Join-Path $work 'IntuneWinAppUtil.exe'
    Invoke-WebRequest -Uri $pin.Url -OutFile $path -UseBasicParsing
    if ((Get-FileHash -LiteralPath $path).Hash -ne $pin.Sha256) { throw "Microsoft's tool isn't the pinned file" }
    $path
}

function Test-SccmScript {
    # There is no Configuration Manager here. The stand-ins have the parameters
    # from Microsoft's documentation, so a misspelt one or a missing value fails.
    param([string]$Script, [string]$Source, $App)
    $shell = [powershell]::Create()
    $null = $shell.AddScript({
            param($Script, $Source, $SiteRoot)
            $ErrorActionPreference = 'Stop'
            $global:calls = @{}
            function global:Get-CMApplication { [CmdletBinding()] param([string]$Name, [switch]$Fast) }
            function global:Get-CMGlobalCondition { [CmdletBinding()] param([string]$Name) }
            function global:New-CMApplication {
                [CmdletBinding()] param([string]$Name, [string]$LocalizedName, [string]$Publisher, [string]$SoftwareVersion)
                $global:calls.Application = $PSBoundParameters
            }
            function global:New-CMDetectionClauseRegistryKeyValue {
                [CmdletBinding()] param([string]$Hive, [switch]$Is64Bit, [string]$KeyName, [string]$ValueName, [string]$PropertyType, [switch]$Value, [string]$ExpressionOperator, [string[]]$ExpectedValue)
                $global:calls.Detection = $PSBoundParameters
                'clause'
            }
            function global:New-CMGlobalConditionRegistryKey {
                [CmdletBinding()] param([string]$Name, [string]$RegistryHive, [string]$KeyName, [bool]$Is64Bit)
                $global:calls.Condition = $PSBoundParameters
                'condition'
            }
            function global:New-CMRequirementRuleExistential {
                [CmdletBinding()] param([object]$InputObject, [bool]$Existential)
                $global:calls.Requirement = $PSBoundParameters
                'rule'
            }
            function global:Add-CMScriptDeploymentType {
                [CmdletBinding()] param([string]$ApplicationName, [string]$DeploymentTypeName, [string]$ContentLocation, [string]$InstallCommand, [string]$UninstallCommand,
                    [ValidateSet('InstallForUser', 'InstallForSystem', 'InstallForSystemIfResourceIsDeviceOtherwiseInstallForUser')][string]$InstallationBehaviorType,
                    [ValidateSet('OnlyWhenUserLoggedOn', 'WhereOrNotUserLoggedOn', 'WhetherOrNotUserLoggedOn', 'OnlyWhenNoUserLoggedOn')][string]$LogonRequirementType,
                    [object[]]$AddDetectionClause, [object[]]$AddRequirement)
                $global:calls.Deployment = $PSBoundParameters
            }
            $null = New-PSDrive -Name ABC -PSProvider FileSystem -Root $SiteRoot -Scope Global
            $null = & $Script -SiteCode ABC -ContentLocation $Source
            $global:calls
        }).AddArgument($Script).AddArgument($Source).AddArgument($work)
    try { $calls = $shell.Invoke() | Select-Object -Last 1 }
    finally { $shell.Dispose() }

    Assert-True ($calls.Application.SoftwareVersion -eq $App.version) 'the SCCM script creates the application'
    Assert-True ($calls.Detection.KeyName -eq $App.registry.key -and $calls.Detection.ExpectedValue -eq $App.version) 'the SCCM script detects the version'
    Assert-True ($calls.Condition.KeyName -eq $App.registry.key -and $calls.Deployment.AddRequirement -eq 'rule') 'the SCCM script only patches PCs that have the app'
    Assert-True ($calls.Deployment.ContentLocation -eq $Source) 'the SCCM script uses the content location'
}

Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
$microsoftTool = Get-MicrosoftTool
$catalog = Get-Content -LiteralPath (Join-Path $repository 'catalog/catalog.json') -Raw | ConvertFrom-Json

foreach ($app in $catalog.apps) {
    Write-Output "$($app.name) $($app.version)"
    $out = Join-Path $work $app.id
    foreach ($target in 'folder', 'sccm', 'intune') {
        Invoke-Silentwrap make $app.id --for $target --out (Join-Path $out $target)
    }
    $folder = (Get-ChildItem -LiteralPath (Join-Path $out 'folder') -Directory).FullName
    $sccm = (Get-ChildItem -LiteralPath (Join-Path $out 'sccm') -Directory).FullName
    $package = (Get-ChildItem -LiteralPath (Join-Path $out 'intune') -Recurse -Filter '*.intunewin').FullName

    # The .intunewin file, both ways round.
    $source = Join-Path $sccm 'Source'
    $expected = Get-FolderHash $source
    $ourXml = Expand-WithDotNet -Package $package -Destination (Join-Path $out 'ours')
    Assert-True (-not (Compare-Object $expected (Get-FolderHash (Join-Path $out 'ours')))) '.NET decrypts our package to the same files'

    $microsoftOut = Join-Path $out 'microsoft'
    $tool = Start-Process -FilePath $microsoftTool -ArgumentList '-c', "`"$source`"", '-s', 'install.cmd', '-o', "`"$microsoftOut`"", '-q' -Wait -PassThru -WindowStyle Hidden
    Assert-True ($tool.ExitCode -eq 0) "Microsoft's tool made a package"
    $theirs = Join-Path $microsoftOut 'install.intunewin'
    Invoke-Silentwrap unpack $theirs (Join-Path $out 'theirs')
    Assert-True (-not (Compare-Object $expected (Get-FolderHash (Join-Path $out 'theirs')))) "we read Microsoft's package to the same files"
    $theirXml = Expand-WithDotNet -Package $theirs -Destination (Join-Path $out 'theirs-dotnet')
    $ourNames = (Get-ElementName $ourXml.DocumentElement) -join ' '
    $theirNames = (Get-ElementName $theirXml.DocumentElement) -join ' '
    Assert-True ($ourNames -eq $theirNames) "our Detection.xml has the same elements as Microsoft's ($theirNames)"
    Assert-True ($ourXml.ApplicationInfo.ToolVersion -eq $theirXml.ApplicationInfo.ToolVersion) "our Detection.xml has the same tool version as Microsoft's ($($theirXml.ApplicationInfo.ToolVersion))"

    Test-SccmScript -Script (Join-Path $sccm 'Create-Application.ps1') -Source $source -App $app

    # The app itself.
    Assert-True ($null -eq (Get-InstalledVersion $app)) 'the app is not on this machine yet, so the requirement rule skips it'
    $older = $OlderInstaller[$app.id]
    if ($older) {
        $olderFile = Join-Path $out 'older.exe'
        Invoke-WebRequest -Uri $older.Url -OutFile $olderFile -UseBasicParsing
        if ((Get-FileHash -LiteralPath $olderFile).Hash -ne $older.Sha256) { throw 'The older installer is not the expected file' }
        $null = Start-Process -FilePath $olderFile -ArgumentList $older.Arguments -Wait -PassThru
        $before = Get-InstalledVersion $app
        Assert-True ($before -and $before -lt [version]$app.version) "an older version ($before) is found but not detected as patched"
    }

    $exit = Invoke-LikeIntune -Folder $folder -Command 'install.cmd'
    Assert-True ($exit -eq 0) "install.cmd ended with exit code $exit"
    $after = Get-InstalledVersion $app
    Assert-True ($after -and $after -ge [version]$app.version) "version $after is detected after installing"

    $exit = Invoke-LikeIntune -Folder $folder -Command 'uninstall.cmd'
    Assert-True ($exit -eq 0) "uninstall.cmd ended with exit code $exit"
    Assert-True ($null -eq (Get-InstalledVersion $app)) 'the app is gone after uninstalling'

    # A failing uninstall must not look like success.
    $exit = Invoke-LikeIntune -Folder $folder -Command 'uninstall.cmd'
    Assert-True ($exit -ne 0) "uninstall.cmd fails when there is nothing to uninstall (exit code $exit)"
}

Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
Write-Output 'Every app passed.'
