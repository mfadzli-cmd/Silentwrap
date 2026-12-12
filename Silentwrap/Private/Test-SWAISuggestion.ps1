function ConvertTo-SWAIInstallerFact {
    <#
    .SYNOPSIS
    Picks the facts about an installer that may be sent to an AI provider.

    .DESCRIPTION
    Only facts read from the installer file: its name, size and hash, its
    version info, the detected type and the markers found. Never the file
    itself, and nothing about this PC or its user. Long marker text is cut
    to 200 characters. The same facts are shown before sending and saved in
    the report.

    .PARAMETER InstallerInfo
    The result of Get-SWInstallerInfo.
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory)]
        [object]$InstallerInfo
    )

    $cut = {
        param($Value, [int]$Length = 200)
        $text = [string]$Value
        if ($text.Length -gt $Length) {
            $text = $text.Substring(0, $Length) + '...'
        }
        return $text
    }

    $evidence = @(
        foreach ($item in @(Get-SWPropertyValue $InstallerInfo 'Evidence' | Where-Object { $_ })) {
            [ordered]@{
                InstallerType = [string](Get-SWPropertyValue $item 'InstallerType')
                Marker        = [string](Get-SWPropertyValue $item 'Marker')
                Detail        = & $cut (Get-SWPropertyValue $item 'Detail')
            }
        }
    )
    return [ordered]@{
        FileName       = [string](Get-SWPropertyValue $InstallerInfo 'FileName')
        FileSize       = Get-SWPropertyValue $InstallerInfo 'FileSize'
        Sha256         = [string](Get-SWPropertyValue $InstallerInfo 'Sha256')
        ProductName    = & $cut (Get-SWPropertyValue $InstallerInfo 'ProductName')
        ProductVersion = & $cut (Get-SWPropertyValue $InstallerInfo 'ProductVersion')
        Publisher      = & $cut (Get-SWPropertyValue $InstallerInfo 'Publisher')
        Architecture   = [string](Get-SWPropertyValue $InstallerInfo 'Architecture')
        DetectedType   = [string](Get-SWPropertyValue $InstallerInfo 'InstallerType')
        Confidence     = [string](Get-SWPropertyValue $InstallerInfo 'Confidence')
        Evidence       = $evidence
    }
}

function Test-SWAISuggestion {
    <#
    .SYNOPSIS
    Checks silent switches suggested by an AI against Silentwrap's safety rules.

    .DESCRIPTION
    Returns the problems found, one text per problem; nothing when the
    switches are acceptable. The rules are in Data/AI/Safety.psd1. Passing
    these checks does not make the switches correct: the Sandbox test still
    has to prove them.

    .PARAMETER InstallArguments
    The suggested install switches. They must not be empty.

    .PARAMETER UninstallArguments
    The suggested uninstall switches. They may be empty.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyString()]
        [AllowNull()]
        [string]$InstallArguments,

        [AllowEmptyString()]
        [AllowNull()]
        [string]$UninstallArguments
    )

    $safety = Import-PowerShellDataFile -LiteralPath (Join-Path -Path $script:SWModuleRoot -ChildPath 'Data/AI/Safety.psd1')
    if (-not $InstallArguments -or -not $InstallArguments.Trim()) {
        'The install switches are empty.'
    }
    foreach ($pair in @(@('install', $InstallArguments), @('uninstall', $UninstallArguments))) {
        $value = [string]$pair[1]
        if (-not $value) {
            continue
        }
        if ($value.Length -gt $safety.MaxLength) {
            'The {0} switches are longer than {1} characters.' -f $pair[0], $safety.MaxLength
            continue
        }
        foreach ($rule in $safety.Rules) {
            if ([regex]::IsMatch($value, $rule.Pattern, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)) {
                'The {0} switches were rejected because the text {1}.' -f $pair[0], $rule.Reason
            }
        }
    }
}
