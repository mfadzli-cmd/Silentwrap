# The AI assist parts of the Silentwrap window: the "AI assist (optional)"
# tab and the "Ask AI for the switches" button in the Review section. See
# Invoke-SWGuiAction.ps1 for the $Gui hashtable.

function Show-SWGuiAISetting {
    <#
    .SYNOPSIS
    Fills the AI assist tab from the saved settings, and shows or hides the Ask AI button.

    .PARAMETER Gui
    The window state from Show-Silentwrap.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Gui
    )

    $c = $Gui.Controls
    $configuration = Get-SWAIConfiguration
    $Gui.State.AI = $configuration
    $Gui.State.LoadingAI = $true
    try {
        foreach ($item in $c.AIProviderCombo.Items) {
            if ([string]$item.Tag -eq $configuration.Provider) {
                $c.AIProviderCombo.SelectedItem = $item
            }
        }
        $settings = Get-SWSetting
        $c.AIModelBox.Text = $settings.AIModel
        $c.AIEndpointBox.Text = $settings.AIEndpoint
        $c.AIWebSearchCheck.IsChecked = [bool]$settings.AIWebSearch
    }
    finally {
        $Gui.State.LoadingAI = $false
    }
    Update-SWGuiAIForm -Gui $Gui
    Update-SWGuiAIPanel -Gui $Gui
}

function Update-SWGuiAIForm {
    <#
    .SYNOPSIS
    Shows the fields the chosen AI provider needs, and where its key comes from.

    .PARAMETER Gui
    The window state from Show-Silentwrap.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Gui
    )

    if (-not $PSCmdlet.ShouldProcess('AI assist tab', 'Update')) {
        return
    }
    $c = $Gui.Controls
    $provider = [string]$c.AIProviderCombo.SelectedItem.Tag
    $off = $provider -eq 'None'
    foreach ($name in @('AIModelBox', 'AIEndpointBox', 'AIKeyBox', 'AIWebSearchCheck', 'AITestButton', 'AIRemoveKeyButton')) {
        $c[$name].IsEnabled = -not $off
    }
    if ($off) {
        $c.AIModelHintText.Text = ''
        $c.AIKeyLabel.Text = 'API key'
        $c.AIKeyStatusText.Text = 'AI assist is off, so Silentwrap never contacts an AI provider. To use a key, first choose its company in AI assist (for a Google key, Google Gemini); the key box then opens.'
        $c.AIEndpointLabel.Visibility = 'Collapsed'
        $c.AIEndpointBox.Visibility = 'Collapsed'
        return
    }
    $info = Get-SWAIProviderInfo -Provider $provider
    $endpointVisibility = 'Collapsed'
    if ($info.NeedsEndpoint) {
        $endpointVisibility = 'Visible'
    }
    $c.AIEndpointLabel.Visibility = $endpointVisibility
    $c.AIEndpointBox.Visibility = $endpointVisibility
    if ($info.NeedsEndpoint) {
        $c.AIModelLabel.Text = 'Deployment name'
        $c.AIModelHintText.Text = 'The name of your model deployment. The endpoint looks like https://contoso.openai.azure.com.'
    }
    else {
        $c.AIModelLabel.Text = 'Model'
        $c.AIModelHintText.Text = ('Leave empty for the default, {0}.' -f $info.DefaultModel)
    }
    $c.AIKeyLabel.Text = ('{0} key' -f $info.Name)
    $key = Get-SWAIKey -Provider $provider -Vault (Get-SWSetting).AIVault
    if ($key.Key) {
        $c.AIKeyStatusText.Text = ('A key is set: {0}. Type a new one to replace it.' -f $key.Source)
    }
    else {
        $c.AIKeyStatusText.Text = ('No key yet. {0}' -f $info.KeyInstructions)
    }
    $key = $null
}

function Update-SWGuiAIPanel {
    <#
    .SYNOPSIS
    Shows the Ask AI button in the Review section when AI assist is set up and it can help.

    .PARAMETER Gui
    The window state from Show-Silentwrap.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Gui
    )

    if (-not $PSCmdlet.ShouldProcess('Review section', 'Update the AI panel')) {
        return
    }
    $c = $Gui.Controls
    $info = $Gui.State.Info
    $visible = $null -ne $Gui.State.AI -and $Gui.State.AI.Enabled -and $null -ne $info -and [string]$info.InstallerType -ne 'Msi'
    $c.AIAutoFixCheck.Visibility = 'Collapsed'
    if ($visible) {
        $c.AIAutoFixCheck.Visibility = 'Visible'
        $c.AIAutoFixCheck.Content = ('If the test fails, let {0} read the logs, fix the switches and test again (up to 3 times)' -f $Gui.State.AI.ProviderName)
        $c.AIAssistPanel.Visibility = 'Visible'
        $c.AskAIButton.Content = 'Ask AI for the switches'
        if ([string]$info.InstallerType -ne 'Unknown') {
            $c.AskAIButton.Content = 'Ask AI to check the switches'
        }
        $c.AIAssistHintText.Text = (' {0} ({1}) researches the vendor''s documented switches. The test still proves them.' -f $Gui.State.AI.ProviderName, $Gui.State.AI.Model)
    }
    else {
        $c.AIAssistPanel.Visibility = 'Collapsed'
    }
}

function Save-SWGuiAISetting {
    <#
    .SYNOPSIS
    Saves the AI assist tab: provider, model, endpoint, web search, and a new key if one was typed.

    .PARAMETER Gui
    The window state from Show-Silentwrap.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Gui
    )

    $c = $Gui.Controls
    $provider = [string]$c.AIProviderCombo.SelectedItem.Tag
    $parameters = @{
        Provider    = $provider
        ErrorAction = 'Stop'
    }
    if ($provider -ne 'None') {
        $parameters.Model = $c.AIModelBox.Text.Trim()
        $parameters.Endpoint = $c.AIEndpointBox.Text.Trim()
        $parameters.WebSearch = [bool]$c.AIWebSearchCheck.IsChecked
        if ($c.AIKeyBox.SecurePassword.Length -gt 0) {
            # The PasswordBox gives a SecureString, so the key is never plain text here.
            $parameters.ApiKey = $c.AIKeyBox.SecurePassword
        }
    }
    $configuration = Set-SWAIConfiguration @parameters
    $c.AIKeyBox.Clear()
    $Gui.State.AI = $configuration
    if ($provider -eq 'None') {
        $c.AIStatusText.Text = 'Saved. AI assist is off.'
    }
    elseif ($configuration.Enabled) {
        $c.AIStatusText.Text = ('Saved. AI assist uses {0} ({1}). Click Test connection to check the key.' -f $configuration.ProviderName, $configuration.Model)
    }
    else {
        $c.AIStatusText.Text = 'Saved, but AI assist is not ready yet: it needs a key' + $(if ((Get-SWAIProviderInfo -Provider $provider).NeedsEndpoint) { ', the endpoint and the deployment name.' } else { '.' })
    }
    Update-SWGuiAIForm -Gui $Gui
    Update-SWGuiAIPanel -Gui $Gui
}

function Invoke-SWGuiAskAI {
    <#
    .SYNOPSIS
    Shows what will be sent, and when the person agrees, asks the AI provider in the background.

    .PARAMETER Gui
    The window state from Show-Silentwrap.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Gui
    )

    $info = $Gui.State.Info
    $configuration = $Gui.State.AI
    if ($null -eq $info -or $null -eq $configuration -or -not $configuration.Enabled) {
        return
    }
    $facts = ConvertTo-SWAIInstallerFact -InstallerInfo $info | ConvertTo-Json -Depth 5
    $search = ''
    if ($configuration.WebSearch) {
        $search = ' It may search the web for the vendor''s documentation.'
    }
    $message = (
        'Silentwrap will send these facts about the installer to {0} ({1}).{2} The installer file itself is not sent, and nothing about this PC or you.{3}{3}{4}{3}{3}Send them?' -f
        $configuration.ProviderName, $configuration.Model, $search, [Environment]::NewLine, $facts
    )
    if (-not (Show-SWGuiMessage -Gui $Gui -YesNo -Icon Question -Message $message)) {
        return
    }

    $c = $Gui.Controls
    $c.AISuggestionBanner.Visibility = 'Visible'
    $c.AISuggestionBanner.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString('#FFF1ECFB')
    $c.AISuggestionTitle.Text = ('Asking {0}. This can take a minute or two while it researches.' -f $configuration.ProviderName)
    $c.AISuggestionText.Text = ''
    $c.AISourcesBox.Text = ''
    $c.FooterText.Text = 'Asking AI for the switches.'
    $Gui.State.TaskKind = 'AI'
    $Gui.State.Task = Start-SWBackgroundTask -Script 'param($Info) Get-SWAISuggestion -InstallerInfo $Info -Confirm:$false' -ArgumentList @(, $info)
    Set-SWGuiBusy -Gui $Gui -Busy $true
    $Gui.Timer.Start()
}

function Show-SWGuiAISuggestion {
    <#
    .SYNOPSIS
    Shows the AI's answer, and fills in the switches when they passed the safety checks.

    .PARAMETER Gui
    The window state from Show-Silentwrap.

    .PARAMETER Suggestion
    The result of Get-SWAISuggestion, or $null when it failed.

    .PARAMETER Errors
    The errors from the request.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Gui,

        [AllowNull()]
        [object]$Suggestion,

        [string[]]$Errors = @()
    )

    $c = $Gui.Controls
    $brush = [System.Windows.Media.BrushConverter]::new()
    $c.AISuggestionBanner.Visibility = 'Visible'
    $c.FooterText.Text = 'Ready.'
    if ($null -eq $Suggestion) {
        $Gui.State.AISuggestion = $null
        $c.AISuggestionBanner.Background = $brush.ConvertFromString('#FFFDE7E7')
        $c.AISuggestionTitle.Text = 'The AI request failed.'
        $c.AISuggestionText.Text = (@($Errors | Where-Object { $_ }) -join [Environment]::NewLine)
        $c.AISourcesBox.Text = ''
        return
    }

    $lines = @(
        foreach ($source in @($Suggestion.Sources)) {
            if ($source.Title) {
                '{0}: {1}' -f $source.Title, $source.Url
            }
            else {
                $source.Url
            }
        }
    )
    $c.AISourcesBox.Text = ''
    if ($lines.Count -gt 0) {
        $c.AISourcesBox.Text = 'Sources:' + [Environment]::NewLine + ($lines -join [Environment]::NewLine)
    }

    $isFix = [string](Get-SWPropertyValue $Suggestion 'Purpose') -eq 'Fix'
    $diagnosis = @()
    if ($isFix -and $Suggestion.Diagnosis) {
        $diagnosis = @('Diagnosis: ' + $Suggestion.Diagnosis)
    }
    if ($Suggestion.Accepted) {
        $Gui.State.AISuggestion = $Suggestion
        $c.InstallArgumentsBox.Text = $Suggestion.InstallArguments
        $c.UninstallArgumentsBox.Text = $Suggestion.UninstallArguments
        $c.AISuggestionBanner.Background = $brush.ConvertFromString('#FFF1ECFB')
        if ($isFix) {
            $c.AISuggestionTitle.Text = ('AI fix {0} of {1} filled in ({2}, {3}; {4} confidence). Click Package and test to try it. The failed package is replaced, and its attempt stays in the report.' -f $Suggestion.Attempt, $Suggestion.MaxAttempts, $Suggestion.ProviderName, $Suggestion.Model, $Suggestion.Confidence)
        }
        else {
            $c.AISuggestionTitle.Text = ('AI-suggested switches filled in ({0}, {1}; {2} confidence). The Sandbox test will prove them.' -f $Suggestion.ProviderName, $Suggestion.Model, $Suggestion.Confidence)
        }
        $c.AISuggestionText.Text = ((@($diagnosis) + @($Suggestion.Reasoning) | Where-Object { $_ }) -join [Environment]::NewLine)
        $c.SwitchesHintText.Text = 'AI-suggested. If you change them, the report says the switches came from you instead.'
    }
    else {
        $Gui.State.AISuggestion = $null
        $c.AISuggestionBanner.Background = $brush.ConvertFromString('#FFFFF4DC')
        if ($isFix) {
            $c.AISuggestionTitle.Text = 'The AI has no new switches to try, so nothing was changed.'
        }
        else {
            $c.AISuggestionTitle.Text = 'The AI did not give usable switches, so nothing was filled in.'
        }
        $c.AISuggestionText.Text = ((@($diagnosis) + @($Suggestion.Problems) + @($Suggestion.Reasoning) | Where-Object { $_ }) -join [Environment]::NewLine)
    }
}

function Update-SWGuiAIFixPanel {
    <#
    .SYNOPSIS
    Shows the Ask AI to fix button under a failed result, with the attempts left.

    .PARAMETER Gui
    The window state from Show-Silentwrap.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Gui
    )

    if (-not $PSCmdlet.ShouldProcess('Result section', 'Update the AI fix panel')) {
        return
    }
    $c = $Gui.Controls
    $result = $Gui.State.Result
    $Gui.State.AIFixAvailable = $false
    $c.AIFixPanel.Visibility = 'Collapsed'
    if ($null -eq $result -or $result.Passed -or [string]$result.InstallerType -eq 'Msi' -or $null -eq $Gui.State.AI -or -not $Gui.State.AI.Enabled) {
        return
    }
    $metadataPath = Join-Path -Path ([string]$result.PackageRoot) -ChildPath 'silentwrap.json'
    if (-not $result.PackageRoot -or -not (Test-Path -LiteralPath $metadataPath -PathType Leaf)) {
        return
    }
    $metadata = Get-Content -LiteralPath $metadataPath -Raw | ConvertFrom-Json
    $maxAttempts = [int](Import-PowerShellDataFile -LiteralPath (Join-Path -Path $script:SWModuleRoot -ChildPath 'Data/AI/Safety.psd1')).MaxFixAttempts
    $used = Get-SWAIFixCount -Metadata $metadata
    $c.AIFixPanel.Visibility = 'Visible'
    if ($used -ge $maxAttempts) {
        $c.AIFixButton.IsEnabled = $false
        $c.AIFixHintText.Text = (' AI has used all {0} fix attempts for this package. The report lists what was tried.' -f $maxAttempts)
        return
    }
    $Gui.State.AIFixAvailable = $true
    $c.AIFixButton.IsEnabled = $null -eq $Gui.State.Task
    $c.AIFixHintText.Text = (' {0} reads the test logs and proposes other switches (attempt {1} of {2}). The next test proves them.' -f $Gui.State.AI.ProviderName, ($used + 1), $maxAttempts)
}

function Invoke-SWGuiAIFix {
    <#
    .SYNOPSIS
    Shows what will be sent about the failed test, and when the person agrees, asks the AI provider in the background.

    .PARAMETER Gui
    The window state from Show-Silentwrap.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Gui
    )

    $result = $Gui.State.Result
    $configuration = $Gui.State.AI
    if ($null -eq $result -or $null -eq $configuration -or -not $configuration.Enabled -or -not $Gui.State.AIFixAvailable) {
        return
    }
    $root = [string]$result.PackageRoot
    $metadata = Get-Content -LiteralPath (Join-Path -Path $root -ChildPath 'silentwrap.json') -Raw | ConvertFrom-Json
    $evidence = ConvertTo-SWAITestEvidence -Metadata $metadata
    $tried = @(
        foreach ($item in $evidence.TriedSwitches) {
            '- install: {0}   uninstall: {1}' -f $item.InstallArguments, $(if ($item.UninstallArguments) { $item.UninstallArguments } else { '(as registered)' })
        }
    )
    $logNames = @($evidence.TestEvidence.Logs | ForEach-Object { $_.Name })
    $logText = 'none'
    if ($logNames.Count -gt 0) {
        $logText = $logNames -join ', '
    }
    $nl = [Environment]::NewLine
    $message = (
        'Silentwrap will send {0} ({1}) the facts about the installer, the switches tried so far, and the evidence of the failed test: exit codes, the Add or Remove Programs entries the install made, and excerpts of these logs: {2}. User and computer names are replaced, and the installer file itself is not sent. The report keeps a copy of everything sent.{3}{3}Switches tried:{3}{4}{3}{3}Send them?' -f
        $configuration.ProviderName, $configuration.Model, $logText, $nl, ($tried -join $nl)
    )
    if (-not (Show-SWGuiMessage -Gui $Gui -YesNo -Icon Question -Message $message)) {
        return
    }

    $c = $Gui.Controls
    $c.AIFixText.Text = ('Asking {0} why the test failed. This can take a minute or two.' -f $configuration.ProviderName)
    $c.AISuggestionBanner.Visibility = 'Visible'
    $c.AISuggestionBanner.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString('#FFF1ECFB')
    $c.AISuggestionTitle.Text = $c.AIFixText.Text
    $c.AISuggestionText.Text = ''
    $c.AISourcesBox.Text = ''
    $c.FooterText.Text = 'Asking AI to fix the switches.'
    $Gui.State.TaskKind = 'AIFix'
    $Gui.State.Task = Start-SWBackgroundTask -Script 'param($Root) Get-SWAIFixSuggestion -PackageRoot $Root -Confirm:$false' -ArgumentList @(, $root)
    Set-SWGuiBusy -Gui $Gui -Busy $true
    $Gui.Timer.Start()
}
