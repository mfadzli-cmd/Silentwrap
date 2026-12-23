function Get-SWSetting {
    <#
    .SYNOPSIS
    Reads the settings the Silentwrap window remembers between runs.

    .DESCRIPTION
    The settings are kept in settings.json in the Silentwrap folder
    (%LOCALAPPDATA%\Silentwrap, or SILENTWRAP_HOME). A missing or unreadable
    file gives the defaults, and a setting the file doesn't have keeps its
    default, so an older file still works.

    The file holds no secrets.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()

    $settings = [ordered]@{
        OutputPath     = ''
        TestHost       = 'Sandbox'
        TimeoutMinutes = 30
        AllowNetwork   = $false
        # AI assist is off until a provider is chosen. The key is never kept here.
        AIProvider     = 'None'
        AIModel        = ''
        AIEndpoint     = ''
        AIWebSearch    = $true
        AIVault        = ''
        # Retry with AI-fixed switches after a failed test, without asking each time.
        AIAutoFix      = $false
    }

    $path = Join-Path -Path (Get-SWCachePath) -ChildPath 'settings.json'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        return $settings
    }
    try {
        $saved = Get-Content -LiteralPath $path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        Write-Verbose "Ignoring the settings file '$path', because it could not be read: $($_.Exception.Message)"
        return $settings
    }
    if ($null -eq $saved) {
        return $settings
    }

    foreach ($name in @($settings.Keys)) {
        $property = $saved.PSObject.Properties[$name]
        if ($null -eq $property -or $null -eq $property.Value) {
            continue
        }
        switch ($name) {
            'TestHost' {
                if ($property.Value -in @('Sandbox', 'Local')) {
                    $settings.TestHost = [string]$property.Value
                }
            }
            'TimeoutMinutes' {
                $minutes = 0
                if ([int]::TryParse([string]$property.Value, [ref]$minutes) -and $minutes -ge 1 -and $minutes -le 240) {
                    $settings.TimeoutMinutes = $minutes
                }
            }
            'AIProvider' {
                if ($property.Value -in @('None', 'Anthropic', 'OpenAI', 'AzureOpenAI', 'Gemini')) {
                    $settings.AIProvider = [string]$property.Value
                }
            }
            { $_ -in @('AllowNetwork', 'AIWebSearch', 'AIAutoFix') } {
                $settings[$name] = [bool]$property.Value
            }
            default {
                $settings[$name] = [string]$property.Value
            }
        }
    }
    return $settings
}
