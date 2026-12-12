function Get-SWAIConfiguration {
    <#
    .SYNOPSIS
    Shows whether AI assist is on, which provider and model it uses, and where the key comes from.

    .DESCRIPTION
    Never shows the key itself, only where it was found: an environment
    variable, a SecretManagement vault, or the file saved for this Windows
    user. With -TestConnection it also sends one short request to the
    provider, with no installer details, to check that the key and model
    work.

    .PARAMETER TestConnection
    Sends a short test request and reports whether it worked.

    .EXAMPLE
    Get-SWAIConfiguration

    Shows the AI settings.

    .EXAMPLE
    Get-SWAIConfiguration -TestConnection

    Checks that the key and model work.

    .OUTPUTS
    Silentwrap.AIConfiguration
    #>
    [CmdletBinding()]
    [OutputType('Silentwrap.AIConfiguration')]
    param(
        [switch]$TestConnection
    )

    $settings = Get-SWSetting
    $provider = $settings.AIProvider
    $configuration = [ordered]@{
        Enabled         = $false
        Provider        = $provider
        ProviderName    = 'Off'
        Model           = ''
        Endpoint        = ''
        WebSearch       = [bool]$settings.AIWebSearch
        Vault           = $settings.AIVault
        KeySource       = 'None'
        HasKey          = $false
        Connection      = $null
        KeyInstructions = ''
    }
    if ($provider -ne 'None') {
        $info = Get-SWAIProviderInfo -Provider $provider
        $configuration.ProviderName = $info.Name
        $configuration.Model = $settings.AIModel
        if (-not $configuration.Model) {
            $configuration.Model = $info.DefaultModel
        }
        if ($info.NeedsEndpoint) {
            $configuration.Endpoint = $settings.AIEndpoint
        }
        $key = Get-SWAIKey -Provider $provider -Vault $settings.AIVault
        $configuration.KeySource = $key.Source
        $configuration.HasKey = [bool]$key.Key
        $configuration.KeyInstructions = $info.KeyInstructions
        $configuration.Enabled = $configuration.HasKey -and [bool]$configuration.Model -and (-not $info.NeedsEndpoint -or [bool]$configuration.Endpoint)
    }
    $output = New-Object -TypeName PSObject -Property $configuration
    $output.PSObject.TypeNames.Insert(0, 'Silentwrap.AIConfiguration')

    if ($TestConnection) {
        if (-not $output.Enabled) {
            $output.Connection = 'Not tested: AI assist is off or has no key. See Set-SWAIConfiguration.'
        }
        else {
            try {
                # No web search: the test should be quick and cheap.
                $request = @{
                    Configuration = [pscustomobject]@{ Provider = $output.Provider; Model = $output.Model; Endpoint = $output.Endpoint; WebSearch = $false }
                    Key           = $key.Key
                    System        = 'You check that a connection works.'
                    Prompt        = 'Reply with the single word OK.'
                    MaxTokens     = 2000
                }
                $answer = Invoke-SWAIRequest @request -ErrorAction Stop
                $output.Connection = 'OK ({0})' -f $answer.Model
            }
            catch {
                $output.Connection = 'Failed: ' + $_.Exception.Message
            }
        }
    }
    $output
}
