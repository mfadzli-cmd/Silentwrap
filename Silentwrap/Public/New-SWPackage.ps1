function New-SWPackage {
    <#
    .SYNOPSIS
    Creates a PSAppDeployToolkit v4 package for an installer.

    .DESCRIPTION
    Detects the installer with Get-SWInstallerInfo (or uses a result you
    pass in), creates a PSADT v4 package with PSADT's own New-ADTTemplate,
    copies the installer into its Files folder and fills in
    Invoke-AppDeployToolkit.ps1 with the install, uninstall and repair
    commands.

    The package is written to a new folder under OutputPath:

        <OutputPath>\<AppName>_<AppVersion>\
            Package\          the PSADT package (the content of the .intunewin)
            silentwrap.json   what Silentwrap detected and generated

    The commands are not proven yet. Test-SWPackage proves them in Windows
    Sandbox. For an .exe installer, the name used to find the app for
    uninstall is taken from the installer's version info until the Sandbox
    test confirms it.

    PSADT is not bundled with Silentwrap. The pinned version is saved from
    the PowerShell Gallery to the Silentwrap cache the first time it is
    needed. Creating a package needs Windows.

    Every value read from the installer is quoted before it is written into
    the script, so a product name cannot inject code.

    .PARAMETER Path
    The .msi or .exe installer.

    .PARAMETER InstallerInfo
    The output of Get-SWInstallerInfo, from the pipeline or a variable.

    .PARAMETER OutputPath
    The folder in which the package folder is created.

    .PARAMETER AppName
    The application name. Defaults to the product name from the installer.

    .PARAMETER AppVendor
    The publisher. Defaults to the publisher from the installer.

    .PARAMETER AppVersion
    The application version. Defaults to the version from the installer.
    Needed when the installer has no version information.

    .PARAMETER AppArchitecture
    x86, x64 or arm64. Defaults to the platform of an MSI.

    .PARAMETER UninstallDisplayName
    For .exe installers: the app's exact name in Add or Remove Programs.
    Defaults to AppName.

    .PARAMETER InstallArguments
    For .exe installers: the silent install switches to use instead of the
    ones Silentwrap detected. Required for an installer that Silentwrap does
    not recognise (type Unknown), for example from the vendor's deployment
    guide. Silentwrap never guesses switches, but it proves yours: run
    Test-SWPackage before you trust them.

    .PARAMETER UninstallArguments
    For .exe installers: the silent switches for the app's uninstaller, used
    instead of the detected ones. When left out for an Unknown installer,
    PSADT runs the uninstall command from the app's uninstall registry entry
    as it is.

    .PARAMETER AISuggestion
    Switches suggested by AI assist (Get-SWAISuggestion) for this installer.
    They are used as -InstallArguments and -UninstallArguments, labelled
    AI-suggested in the package and the report, with the provider, model,
    reasoning, sources and the facts that were sent. Only an accepted
    suggestion for this exact file (same SHA-256) is used, and its switches
    are checked against the safety rules again. Test-SWPackage still has to
    prove them.

    A fix from Get-SWAIFixSuggestion (Purpose Fix) replaces the failed
    package it was made for, so it needs -Force. The switches and failures
    of the earlier attempts are kept in silentwrap.json (PreviousAttempts)
    and their test logs stay in the Tests folder, and the report lists them.

    .PARAMETER Force
    Replaces an existing package folder. Silentwrap only replaces a folder
    that it created (one with a silentwrap.json file).

    .EXAMPLE
    New-SWPackage -Path .\npp.8.9.Installer.x64.exe -OutputPath C:\Packages

    Creates C:\Packages\Notepad_8.9\Package with a filled-in PSADT script.

    .EXAMPLE
    Get-SWInstallerInfo -Path .\setup.exe | New-SWPackage -OutputPath C:\Packages -AppVersion 2.1.0

    Uses the detection result from the pipeline and sets the version.

    .EXAMPLE
    New-SWPackage -Path .\vendor-setup.exe -OutputPath C:\Packages -InstallArguments '-silent -accepteula' -UninstallArguments '-silent'

    Packages an installer that Silentwrap does not recognise, with the
    switches from the vendor's documentation. Test-SWPackage proves them.

    .EXAMPLE
    Get-SWAISuggestion -Path .\vendor-setup.exe | Where-Object Accepted | ForEach-Object { New-SWPackage -Path .\vendor-setup.exe -OutputPath C:\Packages -AISuggestion $_ }

    Packages an installer with switches that AI assist researched. The
    package and report label them as AI-suggested.

    .EXAMPLE
    New-SWPackage -Path .\app.msi -OutputPath C:\Packages -WhatIf

    Shows where the package would be created, without creating it.

    .OUTPUTS
    Silentwrap.Package
    #>
    [CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'Path')]
    [OutputType('Silentwrap.Package')]
    param(
        [Parameter(Mandatory, Position = 0, ParameterSetName = 'Path')]
        [ValidateNotNullOrEmpty()]
        [string]$Path,

        [Parameter(Mandatory, ValueFromPipeline, ParameterSetName = 'InstallerInfo')]
        [PSTypeName('Silentwrap.InstallerInfo')]
        [psobject]$InstallerInfo,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$OutputPath,

        [string]$AppName,

        [string]$AppVendor,

        [string]$AppVersion,

        [ValidateSet('x86', 'x64', 'arm64')]
        [string]$AppArchitecture,

        [string]$UninstallDisplayName,

        [ValidateNotNullOrEmpty()]
        [string]$InstallArguments,

        [AllowEmptyString()]
        [string]$UninstallArguments,

        [PSTypeName('Silentwrap.AISuggestion')]
        [psobject]$AISuggestion,

        [switch]$Force
    )

    process {
        $info = $InstallerInfo
        if ($PSCmdlet.ParameterSetName -eq 'Path') {
            $info = Get-SWInstallerInfo -Path $Path -ErrorAction Stop
        }

        $aiRecord = $null
        if ($AISuggestion) {
            $aiProblems = @()
            if (-not $AISuggestion.Accepted) {
                $aiProblems += 'The AI suggestion was not accepted: ' + (@($AISuggestion.Problems) -join ' ')
            }
            if ([string]$AISuggestion.InstallerSha256 -ne [string]$info.Sha256) {
                $aiProblems += 'The AI suggestion is for a different installer file.'
            }
            $aiProblems += @(Test-SWAISuggestion -InstallArguments $AISuggestion.InstallArguments -UninstallArguments $AISuggestion.UninstallArguments)
            if ($PSBoundParameters.ContainsKey('InstallArguments') -and $InstallArguments -ne $AISuggestion.InstallArguments) {
                $aiProblems += 'Give either -AISuggestion or your own -InstallArguments, not both.'
            }
            if ($aiProblems.Count -gt 0) {
                Write-Error -Message ($aiProblems -join ' ') -Category InvalidArgument -TargetObject $info.Path
                return
            }
            $InstallArguments = $AISuggestion.InstallArguments
            $PSBoundParameters['InstallArguments'] = $InstallArguments
            $isFix = [string](Get-SWPropertyValue $AISuggestion 'Purpose') -eq 'Fix'
            if (-not $PSBoundParameters.ContainsKey('UninstallArguments') -and ($AISuggestion.UninstallArguments -or $isFix)) {
                # A fix gives the complete switches: empty uninstall switches mean the
                # registered uninstaller is silent on its own.
                $UninstallArguments = [string]$AISuggestion.UninstallArguments
                $PSBoundParameters['UninstallArguments'] = $UninstallArguments
            }
            $aiRecord = [ordered]@{
                Provider            = $AISuggestion.ProviderName
                Model               = $AISuggestion.Model
                RequestedAt         = ConvertTo-SWUtcText $AISuggestion.RequestedAt
                WebSearch           = [bool]$AISuggestion.WebSearch
                SkillVersion        = $AISuggestion.SkillVersion
                InstallArguments    = $AISuggestion.InstallArguments
                UninstallArguments  = $AISuggestion.UninstallArguments
                Confidence          = $AISuggestion.Confidence
                InstallerTechnology = $AISuggestion.InstallerTechnology
                Reasoning           = $AISuggestion.Reasoning
                Sources             = @($AISuggestion.Sources | ForEach-Object { [ordered]@{ Title = $_.Title; Url = $_.Url } })
                SentFacts           = $AISuggestion.SentFacts
            }
            $aiRecord.Id = [string](Get-SWPropertyValue $AISuggestion 'Id')
            if ($isFix) {
                $aiRecord.Purpose = 'Fix'
                $aiRecord.Attempt = Get-SWPropertyValue $AISuggestion 'Attempt'
                $aiRecord.MaxAttempts = Get-SWPropertyValue $AISuggestion 'MaxAttempts'
                $aiRecord.Diagnosis = [string](Get-SWPropertyValue $AISuggestion 'Diagnosis')
                $aiRecord.SentEvidence = Get-SWPropertyValue $AISuggestion 'SentEvidence'
            }
            else {
                $aiRecord.Purpose = 'Research'
            }
        }

        $customSwitches = $PSBoundParameters.ContainsKey('InstallArguments') -or $PSBoundParameters.ContainsKey('UninstallArguments')
        if ($customSwitches -and $info.InstallerType -eq 'Msi') {
            Write-Error -Message '-InstallArguments and -UninstallArguments are for .exe installers. An MSI is installed with the standard Windows Installer switches.' -Category InvalidArgument -TargetObject $info.Path
            return
        }
        if ($info.InstallerType -eq 'Unknown' -and -not $InstallArguments) {
            Write-Error -Message "Silentwrap could not recognise '$($info.FileName)', so it does not know its silent switches and will not guess them. If the vendor documents silent switches, give them with -InstallArguments (and -UninstallArguments); the Sandbox test will prove them." -Category InvalidData -TargetObject $info.Path
            return
        }
        $installArgumentList = $info.InstallArguments
        if ($PSBoundParameters.ContainsKey('InstallArguments')) {
            $installArgumentList = $InstallArguments
        }
        $uninstallArgumentList = $info.UninstallArguments
        if ($PSBoundParameters.ContainsKey('UninstallArguments')) {
            $uninstallArgumentList = $UninstallArguments
        }
        if (-not (Test-Path -LiteralPath $info.Path -PathType Leaf)) {
            Write-Error -Message "The installer '$($info.Path)' no longer exists." -Category ObjectNotFound -TargetObject $info.Path
            return
        }

        # Work out the app details: parameters first, then what the installer says.
        $name = $AppName
        if (-not $name) {
            $name = $info.ProductName
        }
        $vendor = $AppVendor
        if (-not $vendor) {
            $vendor = $info.Publisher
        }
        $version = $AppVersion
        if (-not $version) {
            $version = $info.ProductVersion
        }
        $architecture = $AppArchitecture
        if (-not $architecture -and $info.Architecture -in @('x86', 'x64', 'arm64')) {
            $architecture = $info.Architecture
        }
        if (-not $version) {
            Write-Error -Message "No version was found in '$($info.FileName)'. Give one with -AppVersion." -Category InvalidData -TargetObject $info.Path
            return
        }
        $displayName = $UninstallDisplayName
        if (-not $displayName) {
            $displayName = $name
        }

        $folderName = [regex]::Replace(('{0}_{1}' -f $name, $version), '[^A-Za-z0-9._-]+', '_')
        $folderName = [regex]::Replace($folderName, '_{2,}', '_').Trim('_', '.')
        if ($folderName.Length -gt 80) {
            $folderName = $folderName.Substring(0, 80).Trim('_', '.')
        }
        $root = Join-Path -Path $OutputPath -ChildPath $folderName
        $metadataPath = Join-Path -Path $root -ChildPath 'silentwrap.json'

        if (Test-Path -LiteralPath $root) {
            if (-not (Test-Path -LiteralPath $metadataPath -PathType Leaf)) {
                Write-Error -Message "'$root' already exists and was not created by Silentwrap, so it is left alone. Choose another -OutputPath." -Category ResourceExists -TargetObject $root
                return
            }
            if (-not $Force) {
                Write-Error -Message "'$root' already exists. Use -Force to replace it." -Category ResourceExists -TargetObject $root
                return
            }
        }

        if (-not $PSCmdlet.ShouldProcess($root, "Create a PSADT package for $($info.FileName)")) {
            return
        }

        # A fix replaces the failed package, but the earlier attempts stay on record:
        # their switches and failures go into the new silentwrap.json and their test
        # logs stay in Tests\.
        $previousAttempts = @()
        $keptTests = $null
        if ($aiRecord -and $aiRecord.Purpose -eq 'Fix' -and (Test-Path -LiteralPath $metadataPath -PathType Leaf)) {
            $oldMetadata = Get-Content -LiteralPath $metadataPath -Raw | ConvertFrom-Json
            $oldId = [string](Get-SWPropertyValue $oldMetadata 'AISuggestion.Id')
            if ($oldId -and $oldId -eq [string]$aiRecord.Id) {
                Write-Error -Message 'This AI fix has already been packaged and tested. Ask for a new one with Get-SWAIFixSuggestion.' -Category InvalidOperation -TargetObject $root
                return
            }
            $previousAttempts = @(Get-SWPreviousAttempt -PackageRoot $root -Metadata $oldMetadata -Suggestion $AISuggestion -InstallerSha256 $info.Sha256)
            $testsPath = Join-Path -Path $root -ChildPath 'Tests'
            if ($previousAttempts.Count -gt 0 -and (Test-Path -LiteralPath $testsPath)) {
                # Next to the package, so the move stays on the same drive.
                $keptTests = Join-Path -Path (Split-Path -Path $root -Parent) -ChildPath ('.silentwrap-tests-' + [guid]::NewGuid().ToString('N'))
                Move-Item -LiteralPath $testsPath -Destination $keptTests
            }
        }

        if (Test-Path -LiteralPath $root) {
            Remove-Item -LiteralPath $root -Recurse -Force
        }
        New-Item -ItemType Directory -Path $root -Force | Out-Null
        $root = (Resolve-Path -LiteralPath $root).Path
        $metadataPath = Join-Path -Path $root -ChildPath 'silentwrap.json'
        if ($keptTests) {
            Move-Item -LiteralPath $keptTests -Destination (Join-Path -Path $root -ChildPath 'Tests')
        }

        $packagePath = Invoke-SWAdtTemplate -Destination $root -Name 'Package'
        $filesPath = Join-Path -Path $packagePath -ChildPath 'Files'
        New-Item -ItemType Directory -Path $filesPath -Force | Out-Null
        Get-ChildItem -LiteralPath $filesPath -Filter '*.txt' -File | Where-Object { $_.Name -like 'Add * Here.txt' } | Remove-Item -Force
        Copy-Item -LiteralPath $info.Path -Destination (Join-Path -Path $filesPath -ChildPath $info.FileName)

        $warnings = New-Object -TypeName System.Collections.Generic.List[string]
        foreach ($warning in $info.Warnings) {
            $warnings.Add($warning)
        }

        $additionalMsiArguments = @()
        if ($info.InstallerType -eq 'Msi') {
            if (($info.Warnings | Where-Object { $_ -match 'may install per user' }) -or -not $info.ProductCode) {
                # ALLUSERS=1 makes a dual-purpose MSI install for the device. If the
                # tables could not be read, it is added too, to be safe.
                $additionalMsiArguments = @('ALLUSERS=1')
            }
            if (-not $info.ProductCode) {
                $warnings.Add('The ProductCode is not known, so uninstall uses the .msi file. Create the package on Windows to read it.')
            }
        }
        else {
            if ($aiRecord) {
                $warnings.Add("The silent switches were suggested by AI ($($aiRecord.Provider), $($aiRecord.Model)), not detected. Only the Sandbox test shows whether they work.")
            }
            elseif ($customSwitches) {
                $warnings.Add('The silent switches were given with -InstallArguments or -UninstallArguments, not detected. Only the Sandbox test shows whether they work.')
            }
            $warnings.Add("Uninstall looks for an app named exactly '$displayName' in Add or Remove Programs. This name comes from the installer's version info and is not confirmed until the Sandbox test.")
        }
        $warnings.Add('The generated script is not signed. Sign it if your organisation requires signed scripts.')

        $blocks = Get-SWDeploymentBlock -InstallerType $info.InstallerType -FileName $info.FileName `
            -InstallArguments $installArgumentList -UninstallArguments $uninstallArgumentList `
            -ProductCode $info.ProductCode -UninstallDisplayName $displayName -AdditionalMsiArgument $additionalMsiArguments -CustomSwitches:$customSwitches

        $silentwrapVersion = $MyInvocation.MyCommand.Module.Version.ToString()
        $today = (Get-Date).ToString('yyyy-MM-dd')
        $sessionValues = @{
            AppVendor        = ConvertTo-SWPSLiteral -Value $vendor
            AppName          = ConvertTo-SWPSLiteral -Value $name
            AppVersion       = ConvertTo-SWPSLiteral -Value $version
            AppArch          = ConvertTo-SWPSLiteral -Value $architecture
            AppScriptVersion = "'1.0.0'"
            AppScriptDate    = ConvertTo-SWPSLiteral -Value $today
            AppScriptAuthor  = "'Silentwrap'"
        }
        $header = @(
            ('Generated by Silentwrap {0} on {1}.' -f $silentwrapVersion, $today)
            ('Installer: {0} ({1}), SHA256 {2}.' -f (ConvertTo-SWCommentText -Value $info.FileName), $info.InstallerType, $info.Sha256)
            'The commands below are proven by Test-SWPackage, not by this file.'
        )

        $scriptPath = Join-Path -Path $packagePath -ChildPath 'Invoke-AppDeployToolkit.ps1'
        $template = [System.IO.File]::ReadAllText($scriptPath)
        $scriptText = ConvertTo-SWPsadtScript -TemplateText $template -SessionValue $sessionValues -TaskBlock $blocks -HeaderComment $header
        [System.IO.File]::WriteAllText($scriptPath, $scriptText, (New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $true))

        $commands = [ordered]@{
            Install   = 'Invoke-AppDeployToolkit.exe -DeploymentType Install -DeployMode Silent'
            Uninstall = 'Invoke-AppDeployToolkit.exe -DeploymentType Uninstall -DeployMode Silent'
            Repair    = 'Invoke-AppDeployToolkit.exe -DeploymentType Repair -DeployMode Silent'
        }
        $metadata = [ordered]@{
            SchemaVersion             = 1
            CreatedBy                 = "Silentwrap $silentwrapVersion"
            CreatedAt                 = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
            PSAppDeployToolkitVersion = $script:SWDependencies.PSAppDeployToolkit.Version
            Installer                 = [ordered]@{
                FileName           = $info.FileName
                FileSize           = $info.FileSize
                Sha256             = $info.Sha256
                InstallerType      = $info.InstallerType
                Confidence         = $info.Confidence
                InstallArguments   = $installArgumentList
                UninstallArguments = $uninstallArgumentList
                SwitchesSource     = $(if ($aiRecord) { 'AI' } elseif ($customSwitches) { 'User' } else { 'Rules' })
                ProductCode        = $info.ProductCode
                UpgradeCode        = $info.UpgradeCode
                Documentation      = $info.Documentation
                Evidence           = @($info.Evidence)
            }
            App                       = [ordered]@{
                Name                 = $name
                Vendor               = $vendor
                Version              = $version
                Architecture         = $architecture
                UninstallDisplayName = $displayName
            }
            Commands                  = $commands
            Deployment                = $blocks
            Warnings                  = $warnings.ToArray()
        }
        if ($aiRecord) {
            $metadata.AISuggestion = $aiRecord
        }
        if ($previousAttempts.Count -gt 0) {
            $metadata.PreviousAttempts = $previousAttempts
        }
        [System.IO.File]::WriteAllText($metadataPath, ($metadata | ConvertTo-Json -Depth 10), (New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false))

        $output = New-Object -TypeName PSObject -Property ([ordered]@{
                Path                 = $root
                PackagePath          = $packagePath
                ScriptPath           = $scriptPath
                InstallerFile        = Join-Path -Path $filesPath -ChildPath $info.FileName
                AppName              = $name
                AppVendor            = $vendor
                AppVersion           = $version
                AppArchitecture      = $architecture
                InstallerType        = $info.InstallerType
                UninstallDisplayName = $displayName
                InstallCommand       = $commands.Install
                UninstallCommand     = $commands.Uninstall
                Warnings             = $warnings.ToArray()
            })
        $output.PSObject.TypeNames.Insert(0, 'Silentwrap.Package')
        $output
    }
}
