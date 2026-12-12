function Get-SWAISuggestion {
    <#
    .SYNOPSIS
    Asks your AI provider to research the silent switches of an installer Silentwrap doesn't recognise.

    .DESCRIPTION
    Needs AI assist turned on with Set-SWAIConfiguration.

    Sends facts about the installer to the AI provider, with Silentwrap's
    research instructions (Data/AI/research-switches.md in the module). The
    facts are the file name, size and SHA-256, its version info (product,
    version, publisher), the detected type and the markers found. The
    installer file itself is never sent, and nothing about this PC or you.
    Use -WhatIf to see exactly what would be sent.

    The model looks for the vendor's documented switches, on the web when
    web search is on, and answers in a fixed JSON shape with its sources.
    Silentwrap then checks the switches against its safety rules
    (Data/AI/Safety.psd1): anything that chains commands, starts another
    program, contains a URL or a path outside the package, or forces a
    restart is rejected.

    The result is only a suggestion. Accepted is $true when the switches
    passed the safety checks; give them to Invoke-Silentwrap or
    New-SWPackage with -AISuggestion and the Sandbox test proves them. The
    report then labels them as AI-suggested, with the provider, model,
    reasoning, sources and the facts that were sent.

    .PARAMETER Path
    The installer.

    .PARAMETER InstallerInfo
    The result of Get-SWInstallerInfo, instead of -Path.

    .EXAMPLE
    Get-SWAISuggestion -Path .\vendor-setup.exe -WhatIf

    Shows what would be sent to the AI provider, without sending it.

    .EXAMPLE
    $suggestion = Get-SWAISuggestion -Path .\vendor-setup.exe
    if ($suggestion.Accepted) { Invoke-Silentwrap -Path .\vendor-setup.exe -OutputPath C:\Packages -AISuggestion $suggestion }

    Asks for switches and proves them in Windows Sandbox.

    .OUTPUTS
    Silentwrap.AISuggestion
    #>
    [CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'Path')]
    [OutputType('Silentwrap.AISuggestion')]
    param(
        [Parameter(Mandatory, Position = 0, ParameterSetName = 'Path')]
        [ValidateNotNullOrEmpty()]
        [string]$Path,

        [Parameter(Mandatory, ValueFromPipeline, ParameterSetName = 'InstallerInfo')]
        [PSTypeName('Silentwrap.InstallerInfo')]
        [psobject]$InstallerInfo
    )

    process {
        $info = $InstallerInfo
        if ($PSCmdlet.ParameterSetName -eq 'Path') {
            $info = Get-SWInstallerInfo -Path $Path -ErrorAction Stop
        }

        $configuration = Get-SWAIConfiguration
        if ($configuration.Provider -eq 'None') {
            Write-Error -Message 'AI assist is off. Turn it on with Set-SWAIConfiguration -Provider Anthropic (or OpenAI or AzureOpenAI) and your own API key.' -Category NotEnabled
            return
        }
        if (-not $configuration.HasKey) {
            Write-Error -Message ('There is no {0} API key. Save one with Set-SWAIConfiguration -Provider {1} -ApiKey (Read-Host -AsSecureString). {2}' -f $configuration.ProviderName, $configuration.Provider, $configuration.KeyInstructions) -Category AuthenticationError
            return
        }
        if (-not $configuration.Enabled) {
            Write-Error -Message 'AI assist is not fully set up. Run Get-SWAIConfiguration to see what is missing.' -Category NotEnabled
            return
        }

        $facts = ConvertTo-SWAIInstallerFact -InstallerInfo $info
        $factsJson = $facts | ConvertTo-Json -Depth 5
        $prompt = @(
            'Find the silent install and uninstall switches for the installer described below.'
            ''
            '<installer_facts>'
            $factsJson
            '</installer_facts>'
        ) -join "`n"

        $target = '{0} ({1})' -f $configuration.ProviderName, $configuration.Model
        $whatIfText = "Send these installer facts to $target. The installer file itself is not sent:`n$factsJson"
        if (-not $PSCmdlet.ShouldProcess($whatIfText, $target, 'Send installer facts')) {
            return
        }

        $skillPath = Join-Path -Path $script:SWModuleRoot -ChildPath 'Data/AI/research-switches.md'
        $system = [System.IO.File]::ReadAllText($skillPath)
        $key = Get-SWAIKey -Provider $configuration.Provider -Vault $configuration.Vault
        $requestedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        Write-Verbose "Asking $target for silent switches for '$($info.FileName)'."
        $answer = Invoke-SWAIRequest -Configuration $configuration -Key $key.Key -System $system -Prompt $prompt -ErrorAction Stop
        $key = $null

        $parsed = ConvertFrom-SWAIAnswer -Text $answer.Text
        $problems = New-Object -TypeName System.Collections.Generic.List[string]
        $found = $false
        $install = ''
        $uninstall = ''
        $confidence = 'Low'
        $reasoning = ''
        $technology = ''
        $sources = New-Object -TypeName System.Collections.Generic.List[object]
        if ($null -eq $parsed) {
            $problems.Add('The AI answer had no valid JSON result, so it was not used.')
            $reasoning = $answer.Text
        }
        else {
            $found = [bool](Get-SWPropertyValue $parsed 'found')
            $install = ([string](Get-SWPropertyValue $parsed 'installArguments')).Trim()
            $uninstall = ([string](Get-SWPropertyValue $parsed 'uninstallArguments')).Trim()
            $technology = [string](Get-SWPropertyValue $parsed 'installerTechnology')
            $reasoning = [string](Get-SWPropertyValue $parsed 'reasoning')
            $level = [string](Get-SWPropertyValue $parsed 'confidence')
            if ($level -in @('High', 'Medium', 'Low')) {
                $confidence = (Get-Culture).TextInfo.ToTitleCase($level.ToLowerInvariant())
            }
            foreach ($source in @(Get-SWPropertyValue $parsed 'sources' | Where-Object { $_ })) {
                $url = [string](Get-SWPropertyValue $source 'url')
                if ($url -match '^https?://\S+$') {
                    $sources.Add([pscustomobject]@{ Title = [string](Get-SWPropertyValue $source 'title'); Url = $url })
                }
            }
            if (-not $found) {
                $problems.Add('The AI did not find documented silent switches for this installer.')
            }
            else {
                foreach ($problem in @(Test-SWAISuggestion -InstallArguments $install -UninstallArguments $uninstall)) {
                    $problems.Add($problem)
                }
            }
        }
        # Pages the provider cited or searched, after the ones the answer lists.
        foreach ($url in @($answer.Sources)) {
            if (-not ($sources | Where-Object { $_.Url -eq $url })) {
                $sources.Add([pscustomobject]@{ Title = ''; Url = $url })
            }
        }

        $output = New-Object -TypeName PSObject -Property ([ordered]@{
                Accepted            = ($found -and $problems.Count -eq 0)
                InstallArguments    = $install
                UninstallArguments  = $uninstall
                Confidence          = $confidence
                InstallerTechnology = $technology
                Reasoning           = $reasoning
                Sources             = $sources.ToArray()
                Problems            = $problems.ToArray()
                Provider            = $configuration.Provider
                ProviderName        = $configuration.ProviderName
                Model               = $answer.Model
                WebSearch           = [bool]$configuration.WebSearch
                RequestedAt         = $requestedAt
                InstallerSha256     = [string]$info.Sha256
                SentFacts           = $facts
                SkillVersion        = (Get-FileHash -LiteralPath $skillPath -Algorithm SHA256).Hash.Substring(0, 12)
            })
        $output.PSObject.TypeNames.Insert(0, 'Silentwrap.AISuggestion')
        $output
    }
}
