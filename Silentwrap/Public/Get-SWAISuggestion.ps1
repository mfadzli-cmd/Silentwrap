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

        $configuration = Get-SWAIReadyConfiguration
        if ($null -eq $configuration) {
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

        ConvertTo-SWAISuggestion -Answer $answer -Configuration $configuration -InstallerSha256 ([string]$info.Sha256) -Facts $facts -SkillPath $skillPath -RequestedAt $requestedAt -Purpose Research
    }
}
