function Get-SWPsadtModule {
    <#
    .SYNOPSIS
    Returns the path to the pinned PSAppDeployToolkit module manifest.

    .DESCRIPTION
    Looks in the Silentwrap cache for the version pinned in
    Data/Dependencies.psd1. If it is missing, saves it there from the
    PowerShell Gallery. The module is never installed for the user, so it
    does not change which PSAppDeployToolkit version their own scripts use.

    The manifest's version and GUID are checked before the path is returned.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $pin = $script:SWDependencies.PSAppDeployToolkit
    $modulesPath = Join-Path -Path (Get-SWCachePath) -ChildPath 'Modules'
    $manifestPath = Join-Path -Path $modulesPath -ChildPath ('PSAppDeployToolkit/{0}/PSAppDeployToolkit.psd1' -f $pin.Version)

    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
        New-Item -ItemType Directory -Path $modulesPath -Force | Out-Null
        Write-Verbose "Saving PSAppDeployToolkit $($pin.Version) from the PowerShell Gallery to '$modulesPath'."
        Save-Module -Name 'PSAppDeployToolkit' -RequiredVersion $pin.Version -Repository 'PSGallery' -Path $modulesPath -ErrorAction Stop
        if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
            throw "PSAppDeployToolkit $($pin.Version) was saved, but '$manifestPath' does not exist."
        }
    }

    $manifest = Import-PowerShellDataFile -LiteralPath $manifestPath
    if ([string]$manifest.ModuleVersion -ne $pin.Version -or [string]$manifest.GUID -ne $pin.Guid) {
        throw "'$manifestPath' is PSAppDeployToolkit $($manifest.ModuleVersion) with GUID $($manifest.GUID), but Silentwrap needs version $($pin.Version) with GUID $($pin.Guid). Delete the folder and try again."
    }
    return $manifestPath
}

function Invoke-SWAdtTemplate {
    <#
    .SYNOPSIS
    Creates a PSADT v4 package folder with PSADT's own New-ADTTemplate.

    .PARAMETER Destination
    The folder to create the package folder in.

    .PARAMETER Name
    The name of the package folder.

    .OUTPUTS
    The full path of the new package folder.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$Destination,

        [Parameter(Mandatory)]
        [string]$Name
    )

    $manifestPath = Get-SWPsadtModule
    $module = Import-Module -Name $manifestPath -PassThru -Force -ErrorAction Stop
    & $module {
        param($TemplateDestination, $TemplateName)
        New-ADTTemplate -Destination $TemplateDestination -Name $TemplateName -Version 4 -Force
    } $Destination $Name

    $path = Join-Path -Path $Destination -ChildPath $Name
    if (-not (Test-Path -LiteralPath (Join-Path -Path $path -ChildPath 'Invoke-AppDeployToolkit.ps1') -PathType Leaf)) {
        throw "New-ADTTemplate did not create Invoke-AppDeployToolkit.ps1 in '$path'."
    }
    return $path
}
