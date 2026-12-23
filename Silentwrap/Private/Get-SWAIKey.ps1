function Get-SWAIProviderInfo {
    <#
    .SYNOPSIS
    Returns the fixed facts about an AI provider: display name, default model, key variable.

    .PARAMETER Provider
    Anthropic, OpenAI, AzureOpenAI or Gemini.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('Anthropic', 'OpenAI', 'AzureOpenAI', 'Gemini')]
        [string]$Provider
    )

    switch ($Provider) {
        'Anthropic' {
            return @{
                Name            = 'Anthropic'
                DefaultModel    = 'claude-opus-5-5'
                KeyVariable     = 'SILENTWRAP_ANTHROPIC_KEY'
                NeedsEndpoint   = $false
                KeyInstructions = 'Create a key at https://platform.claude.com/settings/keys (it starts with sk-ant-).'
            }
        }
        'OpenAI' {
            return @{
                Name            = 'OpenAI'
                DefaultModel    = 'gpt-6.2-astra'
                KeyVariable     = 'SILENTWRAP_OPENAI_KEY'
                NeedsEndpoint   = $false
                KeyInstructions = 'Create a key at https://platform.openai.com/api-keys (it starts with sk-).'
            }
        }
        'AzureOpenAI' {
            return @{
                Name            = 'Azure OpenAI'
                DefaultModel    = ''
                KeyVariable     = 'SILENTWRAP_AZUREOPENAI_KEY'
                NeedsEndpoint   = $true
                KeyInstructions = 'Use a key of your Azure OpenAI resource (Keys and Endpoint in the Azure portal), and give your deployment name as the model.'
            }
        }
        'Gemini' {
            return @{
                Name            = 'Google Gemini'
                DefaultModel    = 'gemini-4-argon'
                KeyVariable     = 'SILENTWRAP_GEMINI_KEY'
                NeedsEndpoint   = $false
                KeyInstructions = 'Create a key at https://aistudio.google.com/apikey (it starts with AIza).'
            }
        }
    }
}

function Get-SWAIKeyPath {
    <#
    .SYNOPSIS
    Returns the file that holds a provider's key, encrypted with Windows DPAPI.

    .PARAMETER Provider
    Anthropic, OpenAI, AzureOpenAI or Gemini.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$Provider
    )

    return Join-Path -Path (Join-Path -Path (Get-SWCachePath) -ChildPath 'keys') -ChildPath ($Provider.ToLowerInvariant() + '.key')
}

function Get-SWAIKey {
    <#
    .SYNOPSIS
    Finds the API key for an AI provider, and says where it came from.

    .DESCRIPTION
    Looks in this order, and uses the first key it finds:

    1. The environment variable, for example SILENTWRAP_ANTHROPIC_KEY.
    2. A SecretManagement vault, when one is set with
       Set-SWAIConfiguration -Vault (secret name Silentwrap-<Provider>).
    3. The key file saved by Set-SWAIConfiguration -ApiKey, which Windows
       encrypts for the current user on this PC only (DPAPI).

    Returns an object with Key (plain text, or $null) and Source. Callers
    must keep the key out of output, logs and errors.

    .PARAMETER Provider
    Anthropic, OpenAI, AzureOpenAI or Gemini.

    .PARAMETER Vault
    The SecretManagement vault to look in, if any.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('Anthropic', 'OpenAI', 'AzureOpenAI', 'Gemini')]
        [string]$Provider,

        [string]$Vault
    )

    $info = Get-SWAIProviderInfo -Provider $Provider
    $fromEnvironment = [System.Environment]::GetEnvironmentVariable($info.KeyVariable)
    if ($fromEnvironment) {
        return [pscustomobject]@{ Key = $fromEnvironment.Trim(); Source = "Environment variable $($info.KeyVariable)" }
    }

    if ($Vault -and (Get-Command -Name 'Get-Secret' -ErrorAction SilentlyContinue)) {
        try {
            $secret = Get-Secret -Name ('Silentwrap-' + $Provider) -Vault $Vault -AsPlainText -ErrorAction Stop
            if ($secret) {
                return [pscustomobject]@{ Key = ([string]$secret).Trim(); Source = "SecretManagement vault '$Vault'" }
            }
        }
        catch {
            Write-Verbose "No key for $Provider in the vault '$Vault': $($_.Exception.Message)"
        }
    }

    $path = Get-SWAIKeyPath -Provider $Provider
    if ((Test-SWIsWindows) -and (Test-Path -LiteralPath $path -PathType Leaf)) {
        try {
            $secure = Get-Content -LiteralPath $path -Raw -ErrorAction Stop | ConvertTo-SecureString -ErrorAction Stop
            $plain = [System.Net.NetworkCredential]::new('', $secure).Password
            return [pscustomobject]@{ Key = $plain; Source = 'Saved for this Windows user (encrypted with DPAPI)' }
        }
        catch {
            Write-Warning "The saved $($info.Name) key could not be read. It can only be read by the Windows user who saved it, on the same PC. Save it again with Set-SWAIConfiguration -ApiKey."
        }
    }
    return [pscustomobject]@{ Key = $null; Source = 'None' }
}

function Hide-SWSecret {
    <#
    .SYNOPSIS
    Replaces a secret in a text with [redacted], so it can be shown or logged.

    .PARAMETER Text
    The text.

    .PARAMETER Secret
    The secret to remove.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Text,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$Secret
    )

    if (-not $Text) {
        return ''
    }
    if ($Secret -and $Secret.Length -ge 4) {
        $Text = $Text.Replace($Secret, '[redacted]')
    }
    # Also anything that looks like a common API key format.
    return [regex]::Replace($Text, '(sk-ant-[A-Za-z0-9_\-]{8,}|sk-[A-Za-z0-9_\-]{16,}|AIza[A-Za-z0-9_\-]{20,})', '[redacted]')
}

function Get-SWAIKeyProvider {
    <#
    .SYNOPSIS
    Guesses which AI provider an API key belongs to from how it starts.

    .DESCRIPTION
    Anthropic keys start with sk-ant-, Google AI Studio (Gemini) keys with
    AIza, and OpenAI keys with sk-. Azure OpenAI keys have no fixed start,
    so anything else returns $null. Used to warn when a key is pasted under
    the wrong provider; never to send it anywhere.

    .PARAMETER Key
    The API key.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Key
    )

    $text = ([string]$Key).Trim()
    if ($text -match '^sk-ant-') {
        return 'Anthropic'
    }
    if ($text -match '^AIza') {
        return 'Gemini'
    }
    if ($text -match '^sk-') {
        return 'OpenAI'
    }
    return $null
}
