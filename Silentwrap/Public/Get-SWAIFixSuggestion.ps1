function Get-SWAIFixSuggestion {
    <#
    .SYNOPSIS
    Asks your AI provider why a package test failed, and for corrected switches to try.

    .DESCRIPTION
    Needs AI assist turned on with Set-SWAIConfiguration.

    For an .exe package whose last test failed, sends the AI provider the
    installer facts (as Get-SWAISuggestion does), the switches tested so far
    with how each test failed, and the evidence from the last test: exit
    codes, outcomes, detection results, the Add or Remove Programs entries
    the install created, and excerpts of the PSAppDeployToolkit and Windows
    Installer logs. User and computer names are replaced before sending, and
    the installer file is never sent. Use -WhatIf to see exactly what would
    be sent.

    The AI follows Silentwrap's diagnose instructions
    (Data/AI/diagnose-failure.md in the module) and answers with a
    diagnosis and, when it expects different switches to fix the failure,
    new switches. They go through the same safety checks as
    Get-SWAISuggestion, and a combination that was already tested is
    rejected.

    The result is a Silentwrap.AISuggestion with Purpose Fix. Give it to
    Invoke-Silentwrap or New-SWPackage with -AISuggestion and -Force: the
    package is rebuilt with the new switches, the earlier attempts and their
    test logs are kept in the package and listed in the report, and the
    Sandbox test proves the new switches.

    AI may propose fixes for one package at most three times (MaxFixAttempts
    in Data/AI/Safety.psd1). MSI packages are not fixed this way, because an
    MSI always uses the standard Windows Installer switches.

    .PARAMETER PackageRoot
    The package folder whose test failed. Accepts the result of
    Invoke-Silentwrap or Test-SWPackage from the pipeline.

    .EXAMPLE
    Get-SWAIFixSuggestion -PackageRoot C:\Packages\Vendor_1.2 -WhatIf

    Shows what would be sent to the AI provider, without sending it.

    .EXAMPLE
    $fix = Get-SWAIFixSuggestion -PackageRoot C:\Packages\Vendor_1.2
    $fix.Diagnosis
    if ($fix.Accepted) { Invoke-Silentwrap -Path .\vendor-setup.exe -OutputPath C:\Packages -AISuggestion $fix -Force }

    Asks why the test failed and tests the corrected switches.

    .OUTPUTS
    Silentwrap.AISuggestion
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType('Silentwrap.AISuggestion')]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipelineByPropertyName)]
        [Alias('Path')]
        [ValidateNotNullOrEmpty()]
        [string]$PackageRoot
    )

    process {
        $metadataPath = Join-Path -Path $PackageRoot -ChildPath 'silentwrap.json'
        if (-not (Test-Path -LiteralPath $metadataPath -PathType Leaf)) {
            Write-Error -Message "'$PackageRoot' is not a Silentwrap package: it has no silentwrap.json." -Category ObjectNotFound -TargetObject $PackageRoot
            return
        }
        $root = (Resolve-Path -LiteralPath $PackageRoot).Path
        $metadata = Get-Content -LiteralPath (Join-Path -Path $root -ChildPath 'silentwrap.json') -Raw | ConvertFrom-Json

        if ([string](Get-SWPropertyValue $metadata 'Installer.InstallerType') -eq 'Msi') {
            Write-Error -Message 'An MSI package always uses the standard Windows Installer switches, so AI does not propose other switches for it. The report has the logs of the failed test.' -Category InvalidOperation -TargetObject $root
            return
        }
        $tests = @(Get-SWPropertyValue $metadata 'Tests' | Where-Object { $null -ne $_ })
        if ($tests.Count -eq 0) {
            Write-Error -Message 'This package has not been tested yet. Test it with Test-SWPackage first.' -Category InvalidOperation -TargetObject $root
            return
        }
        if ([bool]$tests[$tests.Count - 1].Passed) {
            Write-Error -Message 'This package passed its last test, so there is nothing to fix.' -Category InvalidOperation -TargetObject $root
            return
        }
        $safety = Import-PowerShellDataFile -LiteralPath (Join-Path -Path $script:SWModuleRoot -ChildPath 'Data/AI/Safety.psd1')
        $maxAttempts = [int]$safety.MaxFixAttempts
        $used = Get-SWAIFixCount -Metadata $metadata
        if ($used -ge $maxAttempts) {
            Write-Error -Message ('AI has already proposed fixes {0} times for this package, the most Silentwrap allows. Check the report for what was tried, and give switches from the vendor''s documentation with -InstallArguments.' -f $used) -Category LimitsExceeded -TargetObject $root
            return
        }

        $installerPath = Join-Path -Path $root -ChildPath ('Package/Files/' + [string](Get-SWPropertyValue $metadata 'Installer.FileName'))
        if (-not (Test-Path -LiteralPath $installerPath -PathType Leaf)) {
            Write-Error -Message "The installer is missing from the package: '$installerPath'." -Category ObjectNotFound -TargetObject $root
            return
        }

        $configuration = Get-SWAIReadyConfiguration
        if ($null -eq $configuration) {
            return
        }

        $info = Get-SWInstallerInfo -Path $installerPath -ErrorAction Stop
        $facts = ConvertTo-SWAIInstallerFact -InstallerInfo $info
        $evidence = ConvertTo-SWAITestEvidence -Metadata $metadata
        $factsJson = $facts | ConvertTo-Json -Depth 5
        $triedJson = ConvertTo-Json -InputObject @($evidence.TriedSwitches) -Depth 5
        $evidenceJson = $evidence.TestEvidence | ConvertTo-Json -Depth 6
        $prompt = @(
            'A Silentwrap package test failed. Diagnose why, and propose corrected silent switches if switches can fix it.'
            ''
            '<installer_facts>'
            $factsJson
            '</installer_facts>'
            ''
            '<tried_switches>'
            $triedJson
            '</tried_switches>'
            ''
            '<test_evidence>'
            $evidenceJson
            '</test_evidence>'
        ) -join "`n"

        $attempt = $used + 1
        $target = '{0} ({1})' -f $configuration.ProviderName, $configuration.Model
        $whatIfText = "Send the installer facts, the switches tried and the test evidence to $target (AI fix attempt $attempt of $maxAttempts). The installer file itself is not sent:`n$prompt"
        if (-not $PSCmdlet.ShouldProcess($whatIfText, $target, 'Send test evidence')) {
            return
        }

        $skillPath = Join-Path -Path $script:SWModuleRoot -ChildPath 'Data/AI/diagnose-failure.md'
        $system = [System.IO.File]::ReadAllText($skillPath)
        $key = Get-SWAIKey -Provider $configuration.Provider -Vault $configuration.Vault
        $requestedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        Write-Verbose "Asking $target why the test of '$root' failed (attempt $attempt of $maxAttempts)."
        $answer = Invoke-SWAIRequest -Configuration $configuration -Key $key.Key -System $system -Prompt $prompt -ErrorAction Stop
        $key = $null

        $sentEvidence = [ordered]@{
            TriedSwitches = $evidence.TriedSwitches
            TestEvidence  = $evidence.TestEvidence
        }
        ConvertTo-SWAISuggestion -Answer $answer -Configuration $configuration -InstallerSha256 ([string]$info.Sha256) -Facts $facts -SkillPath $skillPath -RequestedAt $requestedAt `
            -Purpose Fix -Tried $evidence.TriedSwitches -Attempt $attempt -MaxAttempts $maxAttempts -PackageRoot $root -Evidence $sentEvidence
    }
}
