function Get-SWAIReadyConfiguration {
    <#
    .SYNOPSIS
    Returns the AI configuration when AI assist is ready to use, or writes an error.

    .DESCRIPTION
    Used by Get-SWAISuggestion and Get-SWAIFixSuggestion before they send
    anything: AI assist must be turned on, with a key, and fully set up.
    #>
    [CmdletBinding()]
    [OutputType('Silentwrap.AIConfiguration')]
    param()

    $configuration = Get-SWAIConfiguration
    if ($configuration.Provider -eq 'None') {
        Write-Error -Message 'AI assist is off. Turn it on with Set-SWAIConfiguration -Provider Anthropic (or OpenAI, AzureOpenAI or Gemini) and your own API key.' -Category NotEnabled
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
    $configuration
}

function ConvertTo-SWAISuggestion {
    <#
    .SYNOPSIS
    Turns an AI answer into a Silentwrap.AISuggestion, checking it on the way.

    .DESCRIPTION
    Reads the JSON object at the end of the answer, checks the switches
    against the safety rules, and rejects a combination that was already
    tested. Accepted is $true only when the AI said it found switches (or
    can fix the failure) and every check passed.

    .PARAMETER Answer
    The result of Invoke-SWAIRequest.

    .PARAMETER Configuration
    The AI configuration that was used.

    .PARAMETER InstallerSha256
    The SHA-256 of the installer the answer is for.

    .PARAMETER Facts
    The installer facts that were sent.

    .PARAMETER SkillPath
    The skill file that was sent as the system prompt.

    .PARAMETER RequestedAt
    When the request was sent, in UTC.

    .PARAMETER Purpose
    Research (find switches for a new installer) or Fix (correct switches after a failed test).

    .PARAMETER Tried
    For Fix: the switches already tested, as objects with InstallArguments and UninstallArguments.

    .PARAMETER Attempt
    For Fix: which AI fix attempt this is, from 1.

    .PARAMETER MaxAttempts
    For Fix: how many AI fix attempts are allowed.

    .PARAMETER PackageRoot
    For Fix: the package whose failed test was diagnosed.

    .PARAMETER Evidence
    For Fix: the test evidence that was sent.
    #>
    [CmdletBinding()]
    [OutputType('Silentwrap.AISuggestion')]
    param(
        [Parameter(Mandatory)]
        [object]$Answer,

        [Parameter(Mandatory)]
        [object]$Configuration,

        [AllowEmptyString()]
        [string]$InstallerSha256,

        [object]$Facts,

        [Parameter(Mandatory)]
        [string]$SkillPath,

        [string]$RequestedAt,

        [ValidateSet('Research', 'Fix')]
        [string]$Purpose = 'Research',

        [object[]]$Tried = @(),

        [int]$Attempt = 0,

        [int]$MaxAttempts = 0,

        [string]$PackageRoot,

        [object]$Evidence
    )

    $parsed = ConvertFrom-SWAIAnswer -Text $Answer.Text
    $problems = New-Object -TypeName System.Collections.Generic.List[string]
    $found = $false
    $install = ''
    $uninstall = ''
    $confidence = 'Low'
    $reasoning = ''
    $diagnosis = ''
    $technology = ''
    $sources = New-Object -TypeName System.Collections.Generic.List[object]
    if ($null -eq $parsed) {
        $problems.Add('The AI answer had no valid JSON result, so it was not used.')
        $reasoning = [string]$Answer.Text
    }
    else {
        if ($Purpose -eq 'Fix') {
            $found = [bool](Get-SWPropertyValue $parsed 'canFix')
            $diagnosis = [string](Get-SWPropertyValue $parsed 'diagnosis')
        }
        else {
            $found = [bool](Get-SWPropertyValue $parsed 'found')
        }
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
            if ($Purpose -eq 'Fix') {
                $problems.Add('The AI does not expect different switches to fix this failure.')
            }
            else {
                $problems.Add('The AI did not find documented silent switches for this installer.')
            }
        }
        else {
            foreach ($problem in @(Test-SWAISuggestion -InstallArguments $install -UninstallArguments $uninstall)) {
                $problems.Add($problem)
            }
            foreach ($old in @($Tried | Where-Object { $_ })) {
                $oldInstall = ([string](Get-SWPropertyValue $old 'InstallArguments')).Trim()
                $oldUninstall = ([string](Get-SWPropertyValue $old 'UninstallArguments')).Trim()
                if ($oldInstall -ceq $install -and $oldUninstall -ceq $uninstall) {
                    $problems.Add('The AI proposed switches that were already tested and failed.')
                    break
                }
            }
        }
    }
    # Pages the provider cited or searched, after the ones the answer lists.
    foreach ($url in @($Answer.Sources)) {
        if (-not ($sources | Where-Object { $_.Url -eq $url })) {
            $sources.Add([pscustomobject]@{ Title = ''; Url = $url })
        }
    }

    $output = New-Object -TypeName PSObject -Property ([ordered]@{
            Accepted            = ($found -and $problems.Count -eq 0)
            Id                  = [guid]::NewGuid().ToString()
            Purpose             = $Purpose
            InstallArguments    = $install
            UninstallArguments  = $uninstall
            Confidence          = $confidence
            InstallerTechnology = $technology
            Diagnosis           = $diagnosis
            Reasoning           = $reasoning
            Sources             = $sources.ToArray()
            Problems            = $problems.ToArray()
            Provider            = $Configuration.Provider
            ProviderName        = $Configuration.ProviderName
            Model               = $Answer.Model
            WebSearch           = [bool]$Configuration.WebSearch
            RequestedAt         = $RequestedAt
            InstallerSha256     = $InstallerSha256
            SentFacts           = $Facts
            SentEvidence        = $Evidence
            Attempt             = $Attempt
            MaxAttempts         = $MaxAttempts
            PackageRoot         = $PackageRoot
            SkillVersion        = (Get-FileHash -LiteralPath $SkillPath -Algorithm SHA256).Hash.Substring(0, 12)
        })
    $output.PSObject.TypeNames.Insert(0, 'Silentwrap.AISuggestion')
    $output
}

function Get-SWAIFixCount {
    <#
    .SYNOPSIS
    Counts the AI fix attempts already made for a package, from its silentwrap.json.

    .PARAMETER Metadata
    The package's silentwrap.json, as an object.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)]
        [object]$Metadata
    )

    $count = 0
    foreach ($attempt in @(Get-SWPropertyValue $Metadata 'PreviousAttempts' | Where-Object { $_ })) {
        if ([string](Get-SWPropertyValue $attempt 'AI.Purpose') -eq 'Fix') {
            $count++
        }
    }
    if ([string](Get-SWPropertyValue $Metadata 'AISuggestion.Purpose') -eq 'Fix') {
        $count++
    }
    return $count
}

function Get-SWPreviousAttempt {
    <#
    .SYNOPSIS
    Lists the earlier attempts of a package that an AI fix is about to replace.

    .DESCRIPTION
    Returns the package's own PreviousAttempts and, when it was tested, one
    more record for the package as it is now: its switches, where they came
    from, how its last test ended and where its test runs are. Returns
    nothing when the fix was made for another package or another installer
    file, so unrelated history is never carried over.

    .PARAMETER PackageRoot
    The package folder about to be replaced.

    .PARAMETER Metadata
    Its silentwrap.json, as an object.

    .PARAMETER Suggestion
    The AI fix (Silentwrap.AISuggestion with Purpose Fix).

    .PARAMETER InstallerSha256
    The SHA-256 of the installer of the new package.
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory)]
        [string]$PackageRoot,

        [Parameter(Mandatory)]
        [object]$Metadata,

        [Parameter(Mandatory)]
        [object]$Suggestion,

        [string]$InstallerSha256
    )

    $root = (Resolve-Path -LiteralPath $PackageRoot).Path.TrimEnd('\', '/')
    $fixedRoot = [string](Get-SWPropertyValue $Suggestion 'PackageRoot')
    if (-not $fixedRoot -or -not (Test-Path -LiteralPath $fixedRoot) -or (Resolve-Path -LiteralPath $fixedRoot).Path.TrimEnd('\', '/') -ne $root) {
        return
    }
    if ([string](Get-SWPropertyValue $Metadata 'Installer.Sha256') -ne $InstallerSha256) {
        return
    }

    $previous = @(Get-SWPropertyValue $Metadata 'PreviousAttempts' | Where-Object { $_ })
    foreach ($attempt in $previous) {
        $attempt
    }
    $tests = @(Get-SWPropertyValue $Metadata 'Tests' | Where-Object { $null -ne $_ })
    if ($tests.Count -eq 0) {
        return
    }
    $test = $tests[$tests.Count - 1]
    $runPaths = @(
        foreach ($run in @(Get-SWPropertyValue $test 'Runs' | Where-Object { $_ })) {
            $path = [string](Get-SWPropertyValue $run 'RunPath')
            if ($path -and $path.StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase)) {
                $path = $path.Substring($root.Length).TrimStart('\', '/').Replace('\', '/')
            }
            $path
        }
    )
    $ai = $null
    $oldAI = Get-SWPropertyValue $Metadata 'AISuggestion'
    if ($oldAI) {
        $ai = [ordered]@{
            Purpose     = [string](Get-SWPropertyValue $oldAI 'Purpose')
            Provider    = [string](Get-SWPropertyValue $oldAI 'Provider')
            Model       = [string](Get-SWPropertyValue $oldAI 'Model')
            RequestedAt = ConvertTo-SWUtcText (Get-SWPropertyValue $oldAI 'RequestedAt')
            Attempt     = Get-SWPropertyValue $oldAI 'Attempt'
            Confidence  = [string](Get-SWPropertyValue $oldAI 'Confidence')
            Diagnosis   = [string](Get-SWPropertyValue $oldAI 'Diagnosis')
            Reasoning   = [string](Get-SWPropertyValue $oldAI 'Reasoning')
        }
        if (-not $ai.Purpose) {
            $ai.Purpose = 'Research'
        }
    }
    [ordered]@{
        Attempt            = $previous.Count + 1
        SwitchesSource     = [string](Get-SWPropertyValue $Metadata 'Installer.SwitchesSource')
        InstallArguments   = [string](Get-SWPropertyValue $Metadata 'Installer.InstallArguments')
        UninstallArguments = [string](Get-SWPropertyValue $Metadata 'Installer.UninstallArguments')
        Passed             = [bool](Get-SWPropertyValue $test 'Passed')
        FinishedAt         = ConvertTo-SWUtcText (Get-SWPropertyValue $test 'FinishedAt')
        TestHost           = [string](Get-SWPropertyValue $test 'TestHost')
        Failures           = @(@(Get-SWPropertyValue $test 'Failures') | Where-Object { $_ })
        RunPaths           = $runPaths
        AI                 = $ai
    }
}

function ConvertTo-SWUtcText {
    <#
    .SYNOPSIS
    Writes a time from silentwrap.json as UTC text such as 2026-12-12T02:10:27Z.

    .DESCRIPTION
    PowerShell 7 reads ISO times in JSON as DateTime, and Windows PowerShell
    5.1 keeps them as text. Both become the same text here, so they compare
    and display the same way.

    .PARAMETER Value
    The time, as DateTime or text.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()]
        [object]$Value
    )

    if ($null -eq $Value) {
        return ''
    }
    if ($Value -is [datetime]) {
        return $Value.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    }
    return [string]$Value
}
