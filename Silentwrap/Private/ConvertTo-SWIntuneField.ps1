function ConvertTo-SWIntuneField {
    <#
    .SYNOPSIS
    Lists the values to enter in the Intune admin center, in the order of its form.

    .DESCRIPTION
    Turns the Intune settings of a proven package (intune.json) into one
    entry for each field of the "Windows app (Win32)" form, with the field
    names the form uses. Each entry has:

    - Section: the page of the form, only on its first field.
    - Label and Value: the field and what to enter or choose.
    - CanCopy: $true for text to paste, $false for a choice in a list.

    .PARAMETER IntuneApp
    The win32LobApp settings from intune.json.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$IntuneApp
    )

    $read = { param([string]$Name) [string](Get-SWPropertyValue $IntuneApp $Name) }
    $rule = @(Get-SWPropertyValue $IntuneApp 'rules')[0]
    $rows = New-Object -TypeName System.Collections.Generic.List[object]
    $add = {
        param([string]$Section, [string]$Label, [string]$Value, [bool]$CanCopy)
        if ($Value) {
            $rows.Add([pscustomobject]@{ Section = $Section; Label = $Label; Value = $Value; CanCopy = $CanCopy })
        }
    }

    & $add 'App information' 'Name' (& $read 'displayName') $true
    & $add '' 'Description' (& $read 'description') $true
    & $add '' 'Publisher' (& $read 'publisher') $true
    & $add '' 'App version' (& $read 'displayVersion') $true

    & $add 'Program' 'Install command' (& $read 'installCommandLine') $true
    & $add '' 'Uninstall command' (& $read 'uninstallCommandLine') $true
    & $add '' 'Install behavior' 'System' $false
    & $add '' 'Device restart behavior' 'Determine behavior based on return codes' $false

    & $add 'Requirements' 'Operating system architecture' 'x64' $false
    & $add '' 'Minimum operating system' 'The oldest Windows version your devices run' $false

    & $add 'Detection rules' 'Rules format' 'Manually configure detection rules, then Add' $false
    if ([string](Get-SWPropertyValue $rule 'productCode')) {
        & $add '' 'Rule type' 'MSI' $false
        & $add '' 'MSI product code' ([string](Get-SWPropertyValue $rule 'productCode')) $true
        & $add '' 'MSI product version check' 'No' $false
    }
    else {
        & $add '' 'Rule type' 'Registry' $false
        & $add '' 'Key path' ([string](Get-SWPropertyValue $rule 'keyPath')) $true
        if ([string](Get-SWPropertyValue $rule 'operationType') -eq 'version') {
            & $add '' 'Value name' ([string](Get-SWPropertyValue $rule 'valueName')) $true
            & $add '' 'Detection method' 'Version comparison' $false
            & $add '' 'Operator' 'Greater than or equal to' $false
            & $add '' 'Value' ([string](Get-SWPropertyValue $rule 'comparisonValue')) $true
        }
        else {
            & $add '' 'Detection method' 'Key exists' $false
        }
        $is32Bit = 'No'
        if (Get-SWPropertyValue $rule 'check32BitOn64System') {
            $is32Bit = 'Yes'
        }
        & $add '' 'Associated with a 32-bit app on 64-bit clients' $is32Bit $false
    }
    return $rows.ToArray()
}
