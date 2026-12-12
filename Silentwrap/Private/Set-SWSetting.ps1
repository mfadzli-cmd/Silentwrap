function Set-SWSetting {
    <#
    .SYNOPSIS
    Saves the settings the Silentwrap window remembers between runs.

    .DESCRIPTION
    Writes settings.json in the Silentwrap folder (%LOCALAPPDATA%\Silentwrap,
    or SILENTWRAP_HOME). Only the known settings are saved; anything else in
    the hashtable is ignored, so a secret can never end up in the file by
    mistake.

    .PARAMETER Setting
    The settings, as Get-SWSetting returns them.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$Setting
    )

    $known = @('OutputPath', 'TestHost', 'TimeoutMinutes', 'AllowNetwork', 'AIProvider', 'AIModel', 'AIEndpoint', 'AIWebSearch', 'AIVault', 'AIAutoFix')
    $values = [ordered]@{}
    foreach ($name in $known) {
        if ($Setting.Contains($name)) {
            $values[$name] = $Setting[$name]
        }
    }

    $folder = Get-SWCachePath
    $path = Join-Path -Path $folder -ChildPath 'settings.json'
    if (-not $PSCmdlet.ShouldProcess($path, 'Save Silentwrap settings')) {
        return
    }
    if (-not (Test-Path -LiteralPath $folder -PathType Container)) {
        New-Item -ItemType Directory -Path $folder -Force | Out-Null
    }
    [System.IO.File]::WriteAllText($path, ($values | ConvertTo-Json), (New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false))
}
