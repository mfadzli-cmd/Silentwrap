function Invoke-SWComMember {
    <#
    .SYNOPSIS
    Calls a member of a late-bound COM object.

    .DESCRIPTION
    The WindowsInstaller.Installer objects have no type information that
    PowerShell can use, so their members are called through InvokeMember.
    This works the same way in Windows PowerShell 5.1 and PowerShell 7.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$InputObject,

        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [ValidateSet('InvokeMethod', 'GetProperty', 'SetProperty')]
        [string]$MemberType,

        [object[]]$ArgumentList = @()
    )

    $flags = [System.Reflection.BindingFlags]$MemberType
    return $InputObject.GetType().InvokeMember($Name, $flags, $null, $InputObject, $ArgumentList)
}

function Get-SWMsiInfo {
    <#
    .SYNOPSIS
    Reads the Property table and platform of an .msi file.

    .DESCRIPTION
    Uses the Windows Installer COM API, so it only works on Windows. The file
    is opened read-only and every COM object is released before returning, so
    the .msi is not left locked.

    .PARAMETER Path
    The .msi file to read.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    $wanted = @('ProductCode', 'ProductVersion', 'ProductName', 'Manufacturer', 'UpgradeCode', 'ALLUSERS', 'MSIINSTALLPERUSER')
    $properties = @{}
    $template = $null

    $installer = $null
    $database = $null
    $view = $null
    $summary = $null
    try {
        $installer = New-Object -ComObject WindowsInstaller.Installer
        # Mode 0 is msiOpenDatabaseModeReadOnly.
        $database = Invoke-SWComMember -InputObject $installer -Name 'OpenDatabase' -MemberType InvokeMethod -ArgumentList @($Path, 0)
        $view = Invoke-SWComMember -InputObject $database -Name 'OpenView' -MemberType InvokeMethod -ArgumentList @('SELECT `Property`, `Value` FROM `Property`')
        [void](Invoke-SWComMember -InputObject $view -Name 'Execute' -MemberType InvokeMethod)

        while ($true) {
            $record = Invoke-SWComMember -InputObject $view -Name 'Fetch' -MemberType InvokeMethod
            if ($null -eq $record) {
                break
            }
            try {
                $name = Invoke-SWComMember -InputObject $record -Name 'StringData' -MemberType GetProperty -ArgumentList @(1)
                if ($wanted -contains $name) {
                    $properties[$name] = Invoke-SWComMember -InputObject $record -Name 'StringData' -MemberType GetProperty -ArgumentList @(2)
                }
            }
            finally {
                [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($record)
            }
        }
        [void](Invoke-SWComMember -InputObject $view -Name 'Close' -MemberType InvokeMethod)

        # Summary information property 7 (Template) holds the platform, for example 'x64;1033'.
        $summary = Invoke-SWComMember -InputObject $database -Name 'SummaryInformation' -MemberType GetProperty -ArgumentList @(0)
        $template = Invoke-SWComMember -InputObject $summary -Name 'Property' -MemberType GetProperty -ArgumentList @(7)
    }
    finally {
        foreach ($comObject in @($summary, $view, $database, $installer)) {
            if ($null -ne $comObject) {
                [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($comObject)
            }
        }
    }

    $architecture = $null
    if ($template) {
        $platform = ([string]$template).Split(';')[0].Trim()
        $architecture = switch ($platform) {
            'Intel' { 'x86' }
            'x64' { 'x64' }
            'AMD64' { 'x64' }
            'Arm64' { 'arm64' }
            'Arm' { 'arm' }
            '' { 'x86' }
            default { $platform }
        }
    }

    $result = [ordered]@{ Template = $template; Architecture = $architecture }
    foreach ($name in $wanted) {
        $value = $null
        if ($properties.ContainsKey($name)) {
            $value = $properties[$name]
        }
        $result[$name] = $value
    }
    return [pscustomobject]$result
}
