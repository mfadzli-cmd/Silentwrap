function Set-SWAIConfiguration {
    <#
    .SYNOPSIS
    Turns optional AI assist on or off, and saves your own API key securely.

    .DESCRIPTION
    AI assist is optional and off until you turn it on. With it on,
    Silentwrap can ask an AI model to research the silent switches of an
    installer it doesn't recognise (Get-SWAISuggestion, Invoke-Silentwrap
    -AIAssist, or "Ask AI" in Show-Silentwrap). The AI only suggests: its
    answer must pass Silentwrap's safety checks and then the same Windows
    Sandbox test as everything else.

    You use your own account and key with one of these providers:

    - Anthropic (Claude), default model claude-opus-5-5
    - OpenAI, default model gpt-6.2-astra
    - Azure OpenAI, with your resource endpoint and deployment name, for
      organisations that keep AI traffic in their own Azure tenant
    - Google Gemini (Gemini API key from Google AI Studio, starts with
      AIza), default model gemini-4-argon

    Where the key is kept:

    - -ApiKey saves it in %LOCALAPPDATA%\Silentwrap\keys, encrypted by
      Windows (DPAPI) so that only your Windows account on this PC can read
      it. It is never written to settings, logs or reports.
    - -Vault keeps it in a PowerShell SecretManagement vault instead (for
      example SecretStore, Azure Key Vault or KeePass), as the secret
      Silentwrap-<Provider>. The Microsoft.PowerShell.SecretManagement
      module and a registered vault are needed.
    - An environment variable (SILENTWRAP_ANTHROPIC_KEY,
      SILENTWRAP_OPENAI_KEY, SILENTWRAP_AZUREOPENAI_KEY or
      SILENTWRAP_GEMINI_KEY) always wins, for
      automation.

    The other settings go in settings.json in the same folder.

    .PARAMETER Provider
    Anthropic, OpenAI, AzureOpenAI, Gemini, or None to turn AI assist off. Turning
    it off keeps any saved key; use -RemoveKey to delete it.

    .PARAMETER Model
    The model to use. Leave it out for the provider's default. For Azure
    OpenAI, the name of your deployment.

    .PARAMETER Endpoint
    For Azure OpenAI: your resource endpoint, for example
    https://contoso.openai.azure.com.

    .PARAMETER WebSearch
    Whether the model may search the web for the vendor's documentation
    ($true by default). Web search finds better answers and lets the report
    cite its sources. It is billed by the provider.

    .PARAMETER ApiKey
    The API key, as a SecureString (Read-Host -AsSecureString). It is saved
    encrypted for the current Windows user, or in -Vault.

    .PARAMETER Vault
    The SecretManagement vault for the key, instead of the encrypted file.

    .PARAMETER RemoveKey
    Deletes the saved key of the provider (the encrypted file, and the
    secret in -Vault if given).

    .EXAMPLE
    Set-SWAIConfiguration -Provider Anthropic -ApiKey (Read-Host -AsSecureString -Prompt 'Anthropic API key')

    Turns on AI assist with Claude and saves the key for this Windows user.

    .EXAMPLE
    Set-SWAIConfiguration -Provider AzureOpenAI -Endpoint https://contoso.openai.azure.com -Model gpt-55-packaging -ApiKey (Read-Host -AsSecureString)

    Uses an Azure OpenAI deployment in your own tenant.

    .EXAMPLE
    Set-SWAIConfiguration -Provider Gemini -ApiKey (Read-Host -AsSecureString -Prompt 'Gemini API key')

    Uses Google Gemini with a key from Google AI Studio.

    .EXAMPLE
    Set-SWAIConfiguration -Provider None

    Turns AI assist off.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('None', 'Anthropic', 'OpenAI', 'AzureOpenAI', 'Gemini')]
        [string]$Provider,

        [string]$Model,

        [string]$Endpoint,

        [bool]$WebSearch = $true,

        [securestring]$ApiKey,

        [string]$Vault,

        [switch]$RemoveKey
    )

    $settings = Get-SWSetting

    if ($Provider -eq 'None') {
        if ($PSCmdlet.ShouldProcess('AI assist', 'Turn off')) {
            $settings.AIProvider = 'None'
            Set-SWSetting -Setting $settings
        }
        return (Get-SWAIConfiguration)
    }

    $info = Get-SWAIProviderInfo -Provider $Provider
    if ($RemoveKey) {
        $path = Get-SWAIKeyPath -Provider $Provider
        if ((Test-Path -LiteralPath $path) -and $PSCmdlet.ShouldProcess($path, "Delete the saved $($info.Name) key")) {
            Remove-Item -LiteralPath $path -Force
        }
        if ($Vault -and (Get-Command -Name 'Remove-Secret' -ErrorAction SilentlyContinue) -and $PSCmdlet.ShouldProcess("vault '$Vault'", "Delete the $($info.Name) key")) {
            Remove-Secret -Name ('Silentwrap-' + $Provider) -Vault $Vault -ErrorAction SilentlyContinue
        }
    }

    if ($info.NeedsEndpoint) {
        if (-not $Endpoint -and $settings.AIProvider -eq $Provider) {
            $Endpoint = $settings.AIEndpoint
        }
        if ($Endpoint -notmatch '^https://[^\s/]+') {
            Write-Error -Message 'Azure OpenAI needs -Endpoint, the https address of your resource, for example https://contoso.openai.azure.com.' -Category InvalidArgument
            return
        }
        if (-not $Model -and $settings.AIProvider -eq $Provider) {
            $Model = $settings.AIModel
        }
        if (-not $Model) {
            Write-Error -Message 'Azure OpenAI needs -Model, the name of your model deployment.' -Category InvalidArgument
            return
        }
    }

    if ($ApiKey) {
        $plain = [System.Net.NetworkCredential]::new('', $ApiKey).Password
        if (-not $plain.Trim()) {
            Write-Error -Message 'The API key is empty.' -Category InvalidArgument
            return
        }
        $keyProvider = Get-SWAIKeyProvider -Key $plain
        if ($keyProvider -and $keyProvider -ne $Provider -and -not ($keyProvider -eq 'OpenAI' -and $Provider -eq 'AzureOpenAI')) {
            $keyName = (Get-SWAIProviderInfo -Provider $keyProvider).Name
            Write-Error -Message "This looks like a key for $keyName, not for $($info.Name). Use -Provider $keyProvider for it (in the window: choose $keyName in AI assist)." -Category InvalidArgument
            return
        }
        if ($Vault) {
            if (-not (Get-Command -Name 'Set-Secret' -ErrorAction SilentlyContinue)) {
                Write-Error -Message 'To keep the key in a vault, install the Microsoft.PowerShell.SecretManagement module and register a vault, or leave out -Vault to save it encrypted for this Windows user.' -Category NotInstalled
                return
            }
            if ($PSCmdlet.ShouldProcess("vault '$Vault'", "Save the $($info.Name) key")) {
                Set-Secret -Name ('Silentwrap-' + $Provider) -Vault $Vault -SecureStringSecret $ApiKey -ErrorAction Stop
            }
        }
        else {
            if (-not (Test-SWIsWindows)) {
                Write-Error -Message "Saving a key needs Windows, which encrypts it for your account. Elsewhere, set the $($info.KeyVariable) environment variable." -Category NotImplemented
                return
            }
            $path = Get-SWAIKeyPath -Provider $Provider
            if ($PSCmdlet.ShouldProcess($path, "Save the $($info.Name) key, encrypted for this Windows user")) {
                $folder = Split-Path -Path $path -Parent
                if (-not (Test-Path -LiteralPath $folder -PathType Container)) {
                    New-Item -ItemType Directory -Path $folder -Force | Out-Null
                }
                # Without -Key, Windows encrypts it with DPAPI for the current user.
                $encrypted = ConvertFrom-SecureString -SecureString $ApiKey
                [System.IO.File]::WriteAllText($path, $encrypted, (New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false))
            }
        }
        $plain = $null
    }

    if ($PSCmdlet.ShouldProcess('AI assist', "Use $($info.Name)")) {
        $settings.AIProvider = $Provider
        $settings.AIModel = [string]$Model
        $settings.AIEndpoint = [string]$Endpoint
        $settings.AIWebSearch = $WebSearch
        if ($PSBoundParameters.ContainsKey('Vault')) {
            $settings.AIVault = $Vault
        }
        Set-SWSetting -Setting $settings
    }
    Get-SWAIConfiguration
}
