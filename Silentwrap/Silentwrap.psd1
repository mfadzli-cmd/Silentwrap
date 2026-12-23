@{
    RootModule           = 'Silentwrap.psm1'
    ModuleVersion        = '0.1.0'
    GUID                 = 'e3f91d7f-2084-44c6-b9b3-f5dea388cc66'
    Author               = 'Muhamad Fadzli'
    Copyright            = '(c) 2026 Muhamad Fadzli. MIT licence.'
    Description          = 'Turns a Windows installer into an Intune Win32 app package that has already been tested. Works out the silent switches, proves them in Windows Sandbox, then builds the package.'
    PowerShellVersion    = '5.1'
    CompatiblePSEditions = @('Desktop', 'Core')

    FunctionsToExport    = @(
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
    CmdletsToExport      = @()
    VariablesToExport    = @()
    AliasesToExport      = @()

    PrivateData          = @{
        PSData = @{
            Tags       = @('Intune', 'Win32', 'PSADT', 'PSAppDeployToolkit', 'Packaging', 'WindowsSandbox', 'EUC', 'Windows')
            LicenseUri = 'https://github.com/mfadzli-cmd/Silentwrap/blob/main/LICENSE'
            ProjectUri = 'https://github.com/mfadzli-cmd/Silentwrap'
        }
    }
}
