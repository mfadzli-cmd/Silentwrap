function Get-SWPropertyValue {
    <#
    .SYNOPSIS
    Reads a property path such as 'Install.ExitCode' from an object, or $null when any part is missing.

    .PARAMETER InputObject
    The object to read from.

    .PARAMETER Name
    The property path, with parts separated by dots.
    #>
    [CmdletBinding()]
    param(
        [AllowNull()]
        [object]$InputObject,

        [Parameter(Mandatory)]
        [string]$Name
    )

    $value = $InputObject
    foreach ($part in $Name.Split('.')) {
        if ($null -eq $value) {
            return $null
        }
        if ($value -is [System.Collections.IDictionary]) {
            $value = $value[$part]
            continue
        }
        $property = $value.PSObject.Properties[$part]
        if ($null -eq $property) {
            return $null
        }
        $value = $property.Value
    }
    return $value
}
