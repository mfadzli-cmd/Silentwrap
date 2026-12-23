# AI assist (optional)

Silentwrap works fully without AI. If you want help with installers it doesn't recognise, bring your own API key for **Anthropic**, **OpenAI**, **Azure OpenAI** (Azure keeps the traffic in your own tenant) or **Google Gemini**. Choose the provider that issued your key:

| Your key | Starts with | Provider | Get one at |
| --- | --- | --- | --- |
| Anthropic (Claude) | `sk-ant-` | `Anthropic` | https://platform.claude.com/settings/keys |
| OpenAI | `sk-` | `OpenAI` | https://platform.openai.com/api-keys |
| Google Gemini | `AIza` | `Gemini` | https://aistudio.google.com/apikey |
| Azure OpenAI | (no fixed start) | `AzureOpenAI`, with `-Endpoint` and your deployment as `-Model` | Keys and Endpoint of your resource in the Azure portal |

Silentwrap refuses a key that plainly belongs to another provider. Google may use requests made with a free-tier Gemini key to improve its products; a key on a billing-enabled project is not used that way.

```powershell
Set-SWAIConfiguration -Provider Anthropic -ApiKey (Read-Host -AsSecureString -Prompt 'API key')
# or, with a Google key:
Set-SWAIConfiguration -Provider Gemini -ApiKey (Read-Host -AsSecureString -Prompt 'Gemini API key')
Invoke-Silentwrap -Path .\vendor-setup.exe -OutputPath C:\Packages -AIAssist
```

In the window, the same settings are on the **AI assist (optional)** tab: choose the provider in **AI assist** first, and its key box opens. Then **Save** and **Test connection**. The Review step gets an **Ask AI for the switches** button.

When a test fails, the AI can also read why and try again:

```powershell
Invoke-Silentwrap -Path .\vendor-setup.exe -OutputPath C:\Packages -AIAssist -AIFix
```

With `-AIFix`, a failed test of an `.exe` package goes to your AI provider with the switches tried, the exit codes, the Add or Remove Programs entries the install made, and excerpts of the PSADT and Windows Installer logs. It answers with a diagnosis and, when switches can fix it, new ones. Silentwrap rebuilds the package with them and tests again, at most 3 times for one package. Every attempt stays in the package and in the report's **Earlier attempts** table, and the `.intunewin` is built only after a test passes. In the window, a failed result shows an **Ask AI to fix** button (you see what will be sent, then click **Package and test** to try the fix), or tick **If the test fails, let AI fix the switches and test again** to retry without asking. `Get-SWAIFixSuggestion -PackageRoot <folder>` does one diagnosis on its own.

- **The AI follows skills that are kept in this repository.** [`Silentwrap/Data/AI/research-switches.md`](../Silentwrap/Data/AI/research-switches.md) tells it to find the vendor's documented switches (on the web, if you allow it), to say when it doesn't know, and to answer in a fixed JSON format with its sources. [`diagnose-failure.md`](../Silentwrap/Data/AI/diagnose-failure.md) tells it how to read a failed test, never to repeat switches that already failed, and to say when switches can't fix the problem. Improve them with a pull request like any other code.
- **The AI only suggests.** Its switches must pass [safety checks](../Silentwrap/Data/AI/Safety.psd1) and are rejected if they chain commands, start another program, contain a URL or a path outside the package, or force a restart. Then they must pass the same Sandbox test. The report labels them **AI-suggested**, with the provider, model, reasoning and sources.
- **You see what is sent.** Only facts read from the installer are sent: its file name, size and SHA-256, the product name, version and publisher, and the markers Silentwrap found. For a fix, the test evidence is added, with user and computer names replaced. The installer file itself is never sent. `-WhatIf` and the window show what will be sent before anything is sent, and the report records it.
- **Your key stays yours.** By default it is encrypted by Windows (DPAPI) for your account on this PC, in `%LOCALAPPDATA%\Silentwrap\keys`. You can use a SecretManagement vault (`-Vault`) or an environment variable (`SILENTWRAP_ANTHROPIC_KEY` and so on) instead. The key is never written to settings, logs or reports. You pay your provider for what you use.
