function Get-SWVersionInfo {
    <#
    .SYNOPSIS
    Reads the version resource of a Windows executable.

    .DESCRIPTION
    Returns $null values when the file has no version resource. Outside Windows,
    .NET does not read version resources of native executables, so all values
    are $null there.

    .PARAMETER Path
    The file to read.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    $info = $null
    try {
        $info = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($Path)
    }
    catch {
        Write-Verbose "No version information in '$Path': $($_.Exception.Message)"
    }

    $result = [ordered]@{}
    foreach ($name in @('ProductName', 'ProductVersion', 'FileDescription', 'FileVersion', 'CompanyName', 'Comments')) {
        $value = $null
        if ($null -ne $info) {
            $text = [string]$info.$name
            if ($text.Trim()) {
                $value = $text.Trim()
            }
        }
        $result[$name] = $value
    }
    return [pscustomobject]$result
}
