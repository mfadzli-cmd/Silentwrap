<#
.SYNOPSIS
Proves the packages the Rust version makes, on a throwaway Windows machine.

.DESCRIPTION
For every app in catalog/catalog.json, or the ones in -Id:

1. makes the Intune, SCCM and plain folder packages with silentwrap.exe
2. decrypts the .intunewin with .NET, and has silentwrap.exe read one made by
   Microsoft's own tool from the same files
3. runs the SCCM script against stand-ins for Configuration Manager's commands
4. installs an older version first when there is one in $OlderInstaller, then
   runs install.cmd and uninstall.cmd the way Intune does (from a 32-bit
   process) and checks the detection and requirement rules at each step
5. does the same on a PC without the app, with all of its options on
6. for an .msi, does it once more as if it were the admin's own installer

This installs software on the machine, so it only runs where
SILENTWRAP_DISPOSABLE_MACHINE is 1.

.PARAMETER Silentwrap
The silentwrap.exe to test.

.PARAMETER Id
The apps to test. Without it, all of them.

.PARAMETER Passed
A file to write the ids of the apps that passed to.
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'The stand-ins for Configuration Manager run in a shell of their own and share what they were called with.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'The stand-ins only need the parameter names.')]
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$Silentwrap,

    [string[]]$Id,

    [string]$Passed
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

if ($env:SILENTWRAP_DISPOSABLE_MACHINE -ne '1') {
    throw 'This installs and uninstalls software. Set SILENTWRAP_DISPOSABLE_MACHINE=1 on a throwaway machine to run it.'
}

# An older version of each app, to prove that the package patches it.
$OlderInstaller = @{
    '7-zip'             = @{
        Url    = 'https://github.com/ip7z/7zip/releases/download/25.01/7z2501-x64.exe'
        Sha256 = '78AFA2A1C773CAF3CF7EDF62F857D2A8A5DA55FB0FFF5DA416074C0D28B2B55F'
    }
    'acrobat-reader'    = @{
        Url    = 'https://ardownload3.adobe.com/pub/adobe/acrobat/win/AcrobatDC/2500120432/AcroRdrDCx642500120432_MUI.exe'
        Sha256 = '0C438BEA99BBEDD10F0BCF82B591EE6EADF86288C0D52759E3058682FE2F08B8'
    }
    'firefox'           = @{
        Url    = 'https://download-installer.cdn.mozilla.net/pub/firefox/releases/162.0/win64/en-US/Firefox%20Setup%20162.0.exe'
        Sha256 = 'D39A510CB4C0053FF75619CD7EF2A26E6EB7CEA7F3B0BA1DCC441D2002431990'
    }
    'keepassxc'         = @{
        Url    = 'https://github.com/keepassxreboot/keepassxc/releases/download/2.7.10/KeePassXC-2.7.10-Win64.msi'
        Sha256 = '57781A64392D55C950FE734D084B500B836EF5A8029995AE4DFD8D911ABA4B44'
    }
    'notepad-plus-plus' = @{
        Url    = 'https://github.com/notepad-plus-plus/notepad-plus-plus/releases/download/v8.9.9/npp.8.9.9.Installer.x64.exe'
        Sha256 = 'A18CFB33D616C8EECDA0059604D40BDB9D607FBC4EDE857C8BE6E41986464367'
    }
    'putty'             = @{
        Url    = 'https://the.earth.li/~sgtatham/putty/0.83/w64/putty-64bit-0.83-installer.msi'
        Sha256 = 'AA8E5036D973688F1E8622FBE9AB22E037346E0DEF0197BF5E7CDF37DA4E223D'
    }
    'vlc'               = @{
        Url    = 'https://get.videolan.org/vlc/3.0.23/win64/vlc-3.0.23-win64.msi?https=1'
        Sha256 = 'BC4B902A480B98A4A5479327A7F210F06369A59BF727649E320FABA5B4EF1F5E'
    }
    'winzip'            = @{
        Url    = 'https://download.winzip.com/winzip280-64.msi'
        Sha256 = '7A8C5B1BED06A5B4CB66A9EB03AFB5061E0C34051167DCE4A89A7B7F5DAF5998'
    }
    'zoom'              = @{
        Url    = 'https://zoom.us/client/6.2.11.50939/ZoomInstallerFull.msi?archType=x64'
        Sha256 = '8B1F4C71A356C6821697BAEEC7E7EC9D1B80E666CCCD4591741D3936C3D268E5'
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
    # The app list to test is the one in this repository, not the published one.
    & $Silentwrap --no-update @args 2>&1 | ForEach-Object { Write-Verbose "$_" -Verbose }
    if ($LASTEXITCODE -ne 0) { throw "silentwrap $args ended with exit code $LASTEXITCODE" }
}

function Get-DownloadHost {
    # Every host on the way to the file. Only asks for the headers.
    param([string]$Url)
    $handler = [System.Net.Http.HttpClientHandler]::new()
    $handler.AllowAutoRedirect = $false
    $client = [System.Net.Http.HttpClient]::new($handler)
    $client.DefaultRequestHeaders.UserAgent.ParseAdd('Silentwrap')
    $next = [uri]$Url
    try {
        while ($next) {
            $next.Host
            $answer = $client.GetAsync($next, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
            $location = $answer.Headers.Location
            $answer.Dispose()
            $next = if ($location) { [uri]::new($next, $location) }
        }
    }
    finally { $client.Dispose() }
}

function Get-FolderHash {
    param([string]$Path)
    Get-ChildItem -LiteralPath $Path -File | Sort-Object Name | ForEach-Object {
        '{0} {1}' -f $_.Name, (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash
    }
}

function Get-Optional {
    # A property that this app's part of the catalog may not have.
    param($From, [string]$Name)
    if ($From.PSObject.Properties[$Name]) { $From.$Name }
}

function Get-RegistryValue {
    param([string]$Key, [string]$Value)
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', 'Registry64')
    try {
        $found = $base.OpenSubKey($Key)
        if (-not $found) { return $null }
        try { $found.GetValue($Value) } finally { $found.Dispose() }
    }
    finally { $base.Dispose() }
}

function Get-InstalledVersion {
    # The version by the catalog's detection rule. Nothing when the app isn't there.
    param($App)
    $registry = Get-Optional $App.detect 'registry'
    if ($registry) {
        $text = Get-RegistryValue $registry.key $registry.version_value
        if ($text) { [version]$text }
        return
    }
    $msi = Get-Optional $App.detect 'msi'
    $place = if ($msi) { $msi } else { $App.detect.file }
    $file = Get-Item -LiteralPath (Join-Path $env:ProgramFiles "$($place.folder)\$($place.name)") -ErrorAction Ignore
    if (-not $file) { return }
    if ($msi) {
        $key = "SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$($App.uninstall.msi_product)"
        if (Get-RegistryValue $key 'DisplayVersion') { return [version]$App.version }
        return [version]'0.0' # Another version.
    }
    # Intune and SCCM may read the number or the text. Both have to give the same answer.
    $number = $file.VersionInfo.FileVersionRaw
    $wanted = [version](Get-DetectVersion $App)
    if (($number -ge $wanted) -ne ([version]$file.VersionInfo.FileVersion -ge $wanted)) {
        throw "FAILED: $file has the version numbers $number and '$($file.VersionInfo.FileVersion)'"
    }
    $number
}

function Get-DetectVersion {
    param($App)
    $other = Get-Optional $App 'detect_version'
    if ($other) { $other } else { $App.version }
}

function Install-Older {
    # Installs an older version the way the catalog installs the newest one.
    param($App, [hashtable]$Older, [string]$Folder)
    $extension = [System.IO.Path]::GetExtension($App.installer.file_name)
    $file = Join-Path $Folder "older$extension"
    # A mirror can cut a download short, so ask again for one of those.
    $tries = if (Get-Optional $App.installer 'mirrors') { 4 } else { 1 }
    foreach ($try in 1..$tries) {
        # By default this says it's a browser, and VideoLAN shows browsers a page instead.
        Invoke-WebRequest -Uri $Older.Url -OutFile $file -UseBasicParsing -UserAgent 'Silentwrap' -MaximumRetryCount 4 -RetryIntervalSec 15
        $hash = (Get-FileHash -LiteralPath $file).Hash
        if ($hash -eq $Older.Sha256) { break }
        Write-Output "      try $try gave $((Get-Item -LiteralPath $file).Length) bytes with SHA-256 $hash"
    }
    if ($hash -ne $Older.Sha256) { throw "The older installer isn't the expected file. Its SHA-256 is $hash" }
    if ($extension -eq '.msi') { $run = 'msiexec.exe', "/i `"$file`" /qn /norestart" }
    else { $run = $file, $App.install_args }
    $process = Start-Process -FilePath $run[0] -ArgumentList $run[1] -PassThru
    $null = $process.Handle
    if (-not $process.WaitForExit(600000)) { throw 'The older installer didn''t finish in 10 minutes' }
    if ($process.ExitCode -ne 0) { throw "The older installer ended with exit code $($process.ExitCode)" }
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
    if (-not $process.WaitForExit(600000)) {
        $process.Kill()
        throw "$Command didn't finish in 10 minutes"
    }
    $process.ExitCode
}

function Assert-Success {
    # On a failure, shows what Windows Installer wrote about it.
    param([int]$ExitCode, [string]$Command)
    if ($ExitCode -notin 0, 3010) {
        $log = Get-ChildItem -Path $env:TEMP, "$env:windir\Temp" -Filter 'MSI*.LOG' -ErrorAction Ignore | Sort-Object LastWriteTime | Select-Object -Last 1
        if ($log) {
            $lines = Get-Content -LiteralPath $log.FullName
            $failed = @($lines | Select-String -SimpleMatch 'Return value 3' | Select-Object -First 1 -ExpandProperty LineNumber)
            $end = if ($failed) { $failed[0] } else { $lines.Count }
            Write-Output $lines[[Math]::Max(0, $end - 40)..($end - 1)]
        }
    }
    Assert-True ($ExitCode -in 0, 3010) "$Command ended with exit code $ExitCode"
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
    # Every app's test asks for this at the same time, and a busy server answers with 503.
    Invoke-WebRequest -Uri $pin.Url -OutFile $path -UseBasicParsing -MaximumRetryCount 4 -RetryIntervalSec 15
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
            function global:New-CMDetectionClauseRegistryKey {
                [CmdletBinding()] param([string]$Hive, [switch]$Is64Bit, [string]$KeyName, [switch]$Existence)
                $global:calls.Detection = $PSBoundParameters
                'clause'
            }
            function global:New-CMDetectionClauseFile {
                [CmdletBinding()] param([string]$Path, [string]$FileName, [switch]$Is64Bit, [string]$PropertyType, [switch]$Value, [string]$ExpressionOperator, [string[]]$ExpectedValue, [switch]$Existence)
                $global:calls.Detection = $PSBoundParameters
                'clause'
            }
            function global:New-CMGlobalConditionFile {
                [CmdletBinding()] param([string]$Name, [string]$Path, [string]$FileOrFolderName, [bool]$Is64Bit)
                $global:calls.Condition = $PSBoundParameters
                'condition'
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
    $registry = Get-Optional $App.detect 'registry'
    $msi = Get-Optional $App.detect 'msi'
    $detected = if ($registry) { $calls.Detection.KeyName -eq $registry.key }
    elseif ($msi) { $calls.Detection.KeyName -like "*\Uninstall\$($App.uninstall.msi_product)" -and $calls.Detection.Existence }
    else { $calls.Detection.Path -eq "%ProgramFiles%\$($App.detect.file.folder)" -and $calls.Detection.FileName -eq $App.detect.file.name }
    if (-not $msi) { $detected = $detected -and $calls.Detection.ExpectedValue -eq (Get-DetectVersion $App) }
    Assert-True $detected 'the SCCM script detects the version'
    $place = if ($msi) { $msi } else { Get-Optional $App.detect 'file' }
    $condition = if ($registry) { $calls.Condition.KeyName -eq $registry.key }
    else { $calls.Condition.Path -eq "%ProgramFiles%\$($place.folder)" -and $calls.Condition.FileOrFolderName -eq $place.name }
    Assert-True ($condition -and $calls.Deployment.AddRequirement -eq 'rule') 'the SCCM script only patches PCs that have the app'
    Assert-True ($calls.Deployment.ContentLocation -eq $Source) 'the SCCM script uses the content location'
}

function Get-SharedShortcut {
    Get-ChildItem -LiteralPath "$env:PUBLIC\Desktop" -Filter '*.lnk' | Select-Object -ExpandProperty Name
}

function Wait-GoogleUpdater {
    # After Chrome is uninstalled, Google's updater removes itself in the
    # background. Installing Chrome again before it's done fails with 1603.
    $start = Get-Date
    while (Get-Process -Name 'updater' -ErrorAction Ignore | Where-Object { "$($_.Path)" -like '*\Google\*' }) {
        if (((Get-Date) - $start).TotalMinutes -gt 10) { throw "Google's updater is still running after 10 minutes" }
        Start-Sleep -Seconds 2
    }
    $seconds = [int]((Get-Date) - $start).TotalSeconds
    if ($seconds) { Write-Output "      waited $seconds seconds for Google's updater" }
}

function Test-Install {
    # Installs, detects and uninstalls the package in $Folder.
    param($App, [string]$Folder, [switch]$WithOptions)
    $hasShortcutOption = 'no-desktop-shortcut' -in @($App.options | ForEach-Object { $_.id })
    $exit = Invoke-LikeIntune -Folder $Folder -Command 'install.cmd'
    Assert-Success $exit 'install.cmd'
    $after = Get-InstalledVersion $App
    Assert-True ($after -and $after -ge [version](Get-DetectVersion $App)) "version $after is detected after installing"

    $shortcuts = @(Get-SharedShortcut)
    if ($WithOptions) {
        foreach ($file in $App.options | ForEach-Object { Get-Optional $_ 'file' }) {
            $copied = Join-Path $env:ProgramData "$($file.folder)\$($file.name)"
            Assert-True ((Get-Content -LiteralPath $copied) -eq 'A pretend licence') "$copied is on the PC"
        }
    }

    $exit = Invoke-LikeIntune -Folder $Folder -Command 'uninstall.cmd'
    Assert-Success $exit 'uninstall.cmd'
    Assert-True ($null -eq (Get-InstalledVersion $App)) 'the app is gone after uninstalling'
    Wait-GoogleUpdater

    # The app's own shortcuts are the ones that went away with it.
    $left = @(Get-SharedShortcut)
    $own = @($shortcuts | Where-Object { $_ -notin $left })
    if ($hasShortcutOption -and $WithOptions) {
        Assert-True ($own.Count -eq 0) "the option left out the desktop shortcuts ($($own -join ', '))"
    }
    elseif ($hasShortcutOption) {
        Assert-True ($own.Count -gt 0) "without the option there are desktop shortcuts ($($own -join ', '))"
    }
}

function Test-OwnInstaller {
    # Everything about the app has to come from the installer itself this time,
    # or for an .exe, from the app that it installed.
    param($App, [string]$Folder, [string]$Out)
    Write-Output '  As an own installer:'
    $file = Join-Path $Folder $App.installer.file_name
    $isExe = $file -like '*.exe'
    $more = @()
    if ($isExe) {
        Assert-Success (Invoke-LikeIntune -Folder $Folder -Command 'install.cmd') 'install.cmd from the catalog'
        $name = if ($App.id -eq 'acrobat-reader') { 'Adobe Acrobat' } else { $App.name }
        $more = '--installed', $name, "--switches=$($App.install_args)"
        # Neither Firefox nor Windows says how to uninstall Firefox silently.
        if ($App.id -eq 'firefox') { $more += '--uninstall-switches=/S' }
    }
    Invoke-Silentwrap wrap $file --for intune --out (Join-Path $Out 'intune') @more
    Invoke-Silentwrap wrap $file --for folder --out (Join-Path $Out 'folder') @more
    if ($isExe) {
        Assert-Success (Invoke-LikeIntune -Folder $Folder -Command 'uninstall.cmd') 'uninstall.cmd from the catalog'
    }
    $settings = Get-Content -LiteralPath (Get-ChildItem -LiteralPath $Out -Recurse -Filter 'intune-settings.txt').FullName
    $made = (Get-ChildItem -LiteralPath (Join-Path $Out 'folder') -Directory).FullName
    $keys = @($settings | Select-String -Pattern 'Key path:\s+HKEY_LOCAL_MACHINE\\(.+)$' | ForEach-Object { $_.Matches[0].Groups[1].Value })
    Assert-True ($keys.Count -eq 2) "it found where to look: $($keys -join ' and ')"
    $wanted = @($settings | Select-String -Pattern '^\s+Value:\s+(\S+)$' | ForEach-Object { $_.Matches[0].Groups[1].Value })
    Assert-True ($wanted.Count -eq [int]$isExe) "the detection rule asks for $(if ($isExe) { "version $wanted" } else { 'the key only' })"
    $isThere = {
        param([string]$Key)
        $root = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', 'Registry64')
        $found = $root.OpenSubKey($Key)
        $null -ne $found
        if ($found) { $found.Dispose() }
        $root.Dispose()
    }
    $isPatched = {
        if (-not (& $isThere $keys[0])) { return $false }
        if (-not $isExe) { return $true }
        [version](Get-RegistryValue $keys[0] 'DisplayVersion') -ge [version]$wanted[0]
    }
    Assert-True (-not (& $isPatched) -and -not (& $isThere $keys[1])) 'neither rule matches a PC without the app'
    $older = $OlderInstaller[$App.id]
    if ($older) {
        Install-Older -App $App -Older $older -Folder $Out
        Assert-True (-not (& $isPatched) -and (& $isThere $keys[1])) 'an older version meets the requirement rule and is not detected as patched'
    }
    $exit = Invoke-LikeIntune -Folder $made -Command 'install.cmd'
    Assert-Success $exit 'install.cmd'
    $after = Get-InstalledVersion $App
    Assert-True ($after -ge [version](Get-DetectVersion $App)) "version $after is installed"
    Assert-True ((& $isPatched) -and (& $isThere $keys[1])) 'both rules match after installing'
    $exit = Invoke-LikeIntune -Folder $made -Command 'uninstall.cmd'
    Assert-Success $exit 'uninstall.cmd'
    Assert-True (-not (& $isThere $keys[0]) -and $null -eq (Get-InstalledVersion $App)) 'the app is gone after uninstalling'
    Wait-GoogleUpdater
}

# Windows Installer writes a log of everything it does to the temporary folder.
$policy = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Installer'
$null = New-Item -Path $policy -Force
Set-ItemProperty -LiteralPath $policy -Name Logging -Value 'voicewarmup'

Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
$microsoftTool = Get-MicrosoftTool
$catalog = Get-Content -LiteralPath (Join-Path $repository 'catalog/catalog.json') -Raw | ConvertFrom-Json

$unknown = $Id | Where-Object { $_ -notin $catalog.apps.id }
if ($unknown) { throw "The catalog has no $($unknown -join ', ')" }

foreach ($app in $catalog.apps) {
    if ($Id -and $app.id -notin $Id) { continue }
    Write-Output "$($app.name) $($app.version)"
    $out = Join-Path $work $app.id
    if (Get-Optional $app.installer 'newest_only') {
        # The vendor replaces this file at every release, so the catalog can be behind.
        $ErrorActionPreference = 'Continue'
        $answer = (& $Silentwrap make $app.id --for folder --out (Join-Path $out 'folder') 2>&1) -join ' '
        $ErrorActionPreference = 'Stop'
        if ($answer -match 'newer version than the one we tested') {
            Write-Output "::warning::$($app.name) $($app.version) was NOT tested: the vendor has released a newer version. Update the catalog."
            continue
        }
    }
    foreach ($target in 'folder', 'sccm', 'intune') {
        Invoke-Silentwrap make $app.id --for $target --out (Join-Path $out $target)
    }
    $folder = (Get-ChildItem -LiteralPath (Join-Path $out 'folder') -Directory).FullName
    $sccm = (Get-ChildItem -LiteralPath (Join-Path $out 'sccm') -Directory).FullName
    $package = (Get-ChildItem -LiteralPath (Join-Path $out 'intune') -Recurse -Filter '*.intunewin').FullName

    # The addresses that Silentwrap tells people to allow.
    $used = @(Get-DownloadHost $app.installer.url)
    if (Get-Optional $app.installer 'mirrors') { $used = @($used | Select-Object -SkipLast 1) }
    $missing = @($used | Where-Object { $_ -notin $app.installer.hosts })
    Assert-True ($missing.Count -eq 0) "the catalog lists every address the download uses ($($used -join ', '))$($missing | ForEach-Object { ", but not $_" })"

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

    # The app itself. GitHub's machines come with some of the apps.
    if (Get-InstalledVersion $app) {
        Write-Output "  This machine came with $($app.name) $(Get-InstalledVersion $app)"
        if ((Get-InstalledVersion $app) -ge [version](Get-DetectVersion $app)) {
            $null = Invoke-LikeIntune -Folder $folder -Command 'uninstall.cmd'
        }
    }
    if (-not (Get-InstalledVersion $app)) {
        Write-Output '  ok  the requirement rule skips a PC without the app'
        $older = $OlderInstaller[$app.id]
        if ($older) { Install-Older -App $app -Older $older -Folder $out }
    }
    $before = Get-InstalledVersion $app
    if ($before) {
        Assert-True ($before -lt [version](Get-DetectVersion $app)) "an older version ($before) is found but not detected as patched"
    }
    else { Write-Output "  --  no older version to update from" }
    Test-Install -App $app -Folder $folder

    # Again on a PC without the app, with every option on.
    $options = @($app.options | ForEach-Object {
            $file = Get-Optional $_ 'file'
            if ($file) {
                $mine = Join-Path $out "mine$([System.IO.Path]::GetExtension($file.name))"
                Set-Content -LiteralPath $mine -Value 'A pretend licence'
                '--option', "$($_.id)=$mine"
            }
            else { '--option', $_.id }
        })
    if ($options) {
        Invoke-Silentwrap make $app.id --for folder --everyone --out (Join-Path $out 'options') @options
        Test-Install -App $app -Folder (Get-ChildItem -LiteralPath (Join-Path $out 'options') -Directory).FullName -WithOptions
    }

    # A failing uninstall must not look like success.
    $exit = Invoke-LikeIntune -Folder $folder -Command 'uninstall.cmd'
    Assert-True ($exit -ne 0) "uninstall.cmd fails when there is nothing to uninstall (exit code $exit)"

    Test-OwnInstaller -App $app -Folder $folder -Out (Join-Path $out 'own')

    if ($Passed) { Add-Content -LiteralPath $Passed -Value $app.id }
}

Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
Write-Output 'Finished without a failure.'
