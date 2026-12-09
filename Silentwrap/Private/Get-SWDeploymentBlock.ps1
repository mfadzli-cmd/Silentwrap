function Get-SWDeploymentBlock {
    <#
    .SYNOPSIS
    Writes the PSADT commands that install, uninstall and repair the app.

    .DESCRIPTION
    Returns a hashtable with the keys Install, Uninstall and Repair. Each
    value is an array of lines of PowerShell code for the matching place in
    Invoke-AppDeployToolkit.ps1. Every value that comes from the installer
    is quoted with ConvertTo-SWPSLiteral.

    MSI: PSADT's Start-ADTMsiProcess adds the silent MSI switches from its
    config (REBOOT=ReallySuppress /QN) and writes an MSI log. Uninstall uses
    the ProductCode when it is known.

    EXE: Start-ADTProcess runs the installer from the Files folder with the
    documented switches. Uninstall-ADTApplication finds the app by its exact
    name in Add or Remove Programs and runs its uninstaller. When the rules
    say the uninstaller hands over to another process (NSIS), it also waits
    for child processes.

    .PARAMETER InstallerType
    The detected installer type, for example Msi or Nsis.

    .PARAMETER FileName
    The installer's file name in the package's Files folder.

    .PARAMETER InstallArguments
    The silent install arguments for an EXE installer.

    .PARAMETER UninstallArguments
    The silent uninstall arguments for an EXE installer. When empty, PSADT
    uses the arguments in the app's uninstall registry entry.

    .PARAMETER ProductCode
    The MSI ProductCode, when known.

    .PARAMETER UninstallDisplayName
    The name of the app in Add or Remove Programs, for EXE uninstall.

    .PARAMETER AdditionalMsiArgument
    Extra MSI properties, for example ALLUSERS=1.

    .PARAMETER CustomSwitches
    The switches were given by the user, not taken from the rules file. Only
    the comment in the script changes.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [string]$InstallerType,

        [Parameter(Mandatory)]
        [string]$FileName,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$InstallArguments,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$UninstallArguments,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$ProductCode,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$UninstallDisplayName,

        [string[]]$AdditionalMsiArgument = @(),

        [switch]$CustomSwitches
    )

    $file = ConvertTo-SWPSLiteral -Value $FileName

    if ($InstallerType -eq 'Msi') {
        $extra = ''
        if ($AdditionalMsiArgument.Count -gt 0) {
            $extra = ' -AdditionalArgumentList ' + (($AdditionalMsiArgument | ForEach-Object { ConvertTo-SWPSLiteral -Value $_ }) -join ', ')
        }

        if ($ProductCode) {
            $uninstall = @(
                '## Silentwrap: uninstall by ProductCode, so the original .msi file is not needed.'
                ('Start-ADTMsiProcess -Action Uninstall -ProductCode {0}' -f (ConvertTo-SWPSLiteral -Value $ProductCode))
            )
        }
        else {
            $uninstall = @(
                '## Silentwrap: the ProductCode could not be read, so uninstall uses the .msi file in the Files folder.'
                ('Start-ADTMsiProcess -Action Uninstall -FilePath {0}' -f $file)
            )
        }

        return @{
            Install   = @(
                '## Silentwrap: install the MSI. PSADT adds its silent MSI switches from Config\config.psd1 and writes an MSI log.'
                ('Start-ADTMsiProcess -Action Install -FilePath {0}{1}' -f $file, $extra)
            )
            Uninstall = $uninstall
            Repair    = @(
                '## Silentwrap: repair the MSI from the .msi file in the Files folder.'
                ('Start-ADTMsiProcess -Action Repair -FilePath {0}' -f $file)
            )
        }
    }

    if (-not $InstallArguments) {
        throw "No silent install arguments are known for installer type '$InstallerType'."
    }
    if (-not $UninstallDisplayName) {
        throw 'UninstallDisplayName is needed to uninstall an EXE installer.'
    }

    $installCommand = 'Start-ADTProcess -FilePath (Join-Path -Path $adtSession.DirFiles -ChildPath {0}) -ArgumentList {1}' -f $file, (ConvertTo-SWPSLiteral -Value $InstallArguments)
    $uninstallCommand = 'Uninstall-ADTApplication -Name {0} -NameMatch Exact -ApplicationType EXE' -f (ConvertTo-SWPSLiteral -Value $UninstallDisplayName)
    $uninstallNote = '## Silentwrap: uninstall the app registered under this exact name in Add or Remove Programs.'
    if ($UninstallArguments) {
        $uninstallCommand += ' -ArgumentList {0}' -f (ConvertTo-SWPSLiteral -Value $UninstallArguments)
    }
    else {
        $uninstallNote = '## Silentwrap: uninstall the app registered under this exact name, with the arguments from its uninstall registry entry.'
    }
    $rule = Get-SWInstallerRule -Id $InstallerType
    if ($rule -and $rule.ContainsKey('UninstallWaitsForChildProcesses') -and $rule.UninstallWaitsForChildProcesses) {
        $uninstallCommand += ' -WaitForChildProcesses'
    }
    $typeName = ConvertTo-SWCommentText -Value $InstallerType
    $installNote = '## Silentwrap: install with the documented silent switches for {0}.' -f $typeName
    if ($CustomSwitches) {
        $installNote = '## Silentwrap: install with the silent switches given to New-SWPackage (-InstallArguments), proven by Test-SWPackage.'
    }

    return @{
        Install   = @(
            $installNote
            $installCommand
        )
        Uninstall = @(
            $uninstallNote
            $uninstallCommand
        )
        Repair    = @(
            '## Silentwrap: repair runs the installer again with the same switches.'
            $installCommand
        )
    }
}
