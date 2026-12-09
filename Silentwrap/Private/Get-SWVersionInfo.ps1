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

    # The product version as numbers (the fixed part of the version resource).
    # Some installers write a different text: Notepad++ 8.9.9.1 says '8.991'.
    $number = $null
    if ($null -ne $info) {
        $parts = @($info.ProductMajorPart, $info.ProductMinorPart, $info.ProductBuildPart, $info.ProductPrivatePart)
        if (($parts | Measure-Object -Sum).Sum -gt 0) {
            $number = $parts -join '.'
        }
    }
    $result['ProductVersionNumber'] = $number
    return [pscustomobject]$result
}
