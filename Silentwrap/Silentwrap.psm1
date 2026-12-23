Set-StrictMode -Version 2.0

$script:SWModuleRoot = $PSScriptRoot

# Private helpers first, then the public commands that use them.
foreach ($folder in @('Private', 'Public')) {
    $folderPath = Join-Path -Path $PSScriptRoot -ChildPath $folder
    if (Test-Path -LiteralPath $folderPath) {
        foreach ($file in Get-ChildItem -LiteralPath $folderPath -Filter '*.ps1' -File) {
            . $file.FullName
        }
    }
}

# The installer rules are data, not code: the built-in detection and (later) the
# AI checker both read them from this one file.
$script:SWRulesPath = Join-Path -Path $PSScriptRoot -ChildPath 'Data/InstallerRules.psd1'
$script:SWRules = Import-PowerShellDataFile -LiteralPath $script:SWRulesPath

# Pinned versions of the outside tools Silentwrap downloads at runtime.
$script:SWDependencies = Import-PowerShellDataFile -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath 'Data/Dependencies.psd1')

Update-TypeData -TypeName 'Silentwrap.InstallerInfo' -DefaultDisplayPropertySet @(
    'FileName', 'InstallerType', 'Confidence', 'ProductName', 'ProductVersion', 'InstallArguments'
) -Force
Update-TypeData -TypeName 'Silentwrap.TestResult' -DefaultDisplayPropertySet @(
    'AppName', 'Passed', 'TestHost', 'InstallOutcome', 'DetectedAfterInstall', 'UninstallOutcome', 'DetectedAfterUninstall', 'Failures'
) -Force
Update-TypeData -TypeName 'Silentwrap.IntuneWin' -DefaultDisplayPropertySet @(
    'IntuneWinPath', 'FileSize', 'Sha256'
) -Force
Update-TypeData -TypeName 'Silentwrap.Report' -DefaultDisplayPropertySet @(
    'Passed', 'ReportPath', 'IntuneJsonPath'
) -Force
Update-TypeData -TypeName 'Silentwrap.Result' -DefaultDisplayPropertySet @(
    'Passed', 'AppName', 'AppVersion', 'InstallerType', 'IntuneWinPath', 'ReportPath', 'Failures'
) -Force
Update-TypeData -TypeName 'Silentwrap.Package' -DefaultDisplayPropertySet @(
    'AppName', 'AppVersion', 'InstallerType', 'PackagePath', 'InstallCommand'
) -Force
Update-TypeData -TypeName 'Silentwrap.Prerequisite' -DefaultDisplayPropertySet @(
    'Status', 'Check', 'Detail'
) -Force

Update-TypeData -TypeName 'Silentwrap.AISuggestion' -DefaultDisplayPropertySet @(
    'Accepted', 'Purpose', 'InstallArguments', 'UninstallArguments', 'Confidence', 'Diagnosis', 'Reasoning', 'Problems', 'ProviderName', 'Model'
) -Force
Update-TypeData -TypeName 'Silentwrap.AIConfiguration' -DefaultDisplayPropertySet @(
    'Enabled', 'ProviderName', 'Model', 'Endpoint', 'WebSearch', 'KeySource', 'Connection'
) -Force

Update-TypeData -TypeName 'Silentwrap.CatalogApp' -DefaultDisplayPropertySet @(
    'Id', 'Name', 'Publisher', 'Category', 'LatestVersion'
) -Force
Update-TypeData -TypeName 'Silentwrap.CatalogInstaller' -DefaultDisplayPropertySet @(
    'Id', 'Version', 'Architecture', 'Scope', 'InstallerKind', 'FileName', 'SilentArguments', 'InstallerUrl'
) -Force
Update-TypeData -TypeName 'Silentwrap.CatalogDownload' -DefaultDisplayPropertySet @(
    'Id', 'Version', 'Architecture', 'InstallerKind', 'Path', 'Verified'
) -Force
Update-TypeData -TypeName 'Silentwrap.InstalledApp' -DefaultDisplayPropertySet @(
    'Name', 'InstalledVersion', 'LatestVersion', 'Status', 'CatalogId'
) -Force

Export-ModuleMember -Function @(
    'Get-SWInstallerInfo'
    'New-SWPackage'
    'Test-SWPackage'
    'New-SWIntuneWin'
    'Export-SWReport'
    'Invoke-Silentwrap'
    'Show-Silentwrap'
    'Test-SWPrerequisite'
    'Get-SWAISuggestion'
    'Get-SWAIConfiguration'
    'Set-SWAIConfiguration'
    'Get-SWAIFixSuggestion'
    'Get-SWCatalogApp'
    'Get-SWCatalogInstaller'
    'Save-SWCatalogInstaller'
    'Get-SWInstalledApp'
)
