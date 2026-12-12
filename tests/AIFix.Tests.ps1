BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../Silentwrap/Silentwrap.psd1') -Force
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')

    $fixtures = Join-Path ([System.IO.Path]::GetTempPath()) ('silentwrap-tests-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $fixtures | Out-Null
    $installers = Join-Path $fixtures 'installers'
    New-Item -ItemType Directory -Path $installers | Out-Null
    $savedHome = $env:SILENTWRAP_HOME
    $savedKey = $env:SILENTWRAP_ANTHROPIC_KEY
    $testKey = 'sk-ant-test-0123456789abcdefghij'

    # An Anthropic Messages API answer with the given JSON result at the end.
    function New-SWTestAnthropicAnswer {
        param([string]$Json)
        [pscustomobject]@{
            model       = 'claude-opus-5-5'
            stop_reason = 'end_turn'
            content     = @(
                [pscustomobject]@{ type = 'text'; text = ("Diagnosis follows.`n``````json`n{0}`n``````" -f $Json); citations = $null }
            )
        }
    }

    function New-SWTestFixJson {
        param([string]$Install = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART', [string]$Uninstall = '/VERYSILENT /NORESTART', [bool]$CanFix = $true)
        [ordered]@{
            canFix              = $CanFix
            diagnosis           = 'The install timed out because the setup showed a licence dialog.'
            installerTechnology = 'Inno Setup'
            installArguments    = $Install
            uninstallArguments  = $Uninstall
            confidence          = 'Medium'
            reasoning           = 'Inno Setup documents /VERYSILENT and /SUPPRESSMSGBOXES.'
            sources             = @([ordered]@{ title = 'Inno Setup command line'; url = 'https://vendor.example/inno' })
        } | ConvertTo-Json -Depth 4
    }

    # A package whose last test failed, with a result.json and a PSADT log, made without PSADT.
    function New-SWTestFailedPackage {
        param([string]$Output, [string]$InstallerPath, [string]$InstallerType = 'Unknown', [object[]]$PreviousAttempts = @(), $AISuggestion = $null)
        $root = Join-Path $Output ('Vendor_1.0-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
        $files = Join-Path $root 'Package/Files'
        New-Item -ItemType Directory -Path $files -Force | Out-Null
        Copy-Item -LiteralPath $InstallerPath -Destination $files
        $run = Join-Path $root 'Tests/20261212-020000'
        New-Item -ItemType Directory -Path (Join-Path $run 'results/logs') -Force | Out-Null
        [ordered]@{
            ComputerName           = 'SANDBOX-PC-42'
            Install                = [ordered]@{ ExitCode = $null; Outcome = 'TimedOut'; DurationSeconds = 1800 }
            Uninstall              = [ordered]@{ ExitCode = 0; Outcome = 'Success'; DurationSeconds = 3 }
            DetectedAfterInstall   = $false
            DetectedAfterUninstall = $null
            AddedEntries           = @()
            Failures               = @('Install ended with exit code  (TimedOut).')
        } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $run 'results/result.json')
        $log = @(1..120 | ForEach-Object { "Line $_ C:\Users\WDAGUtilityAccount\AppData\Local\Temp on SANDBOX-PC-42" }) +
        '[Start-ADTProcess] Executing [Files\vendor-setup.exe /S]' + 'Error: the process timed out.' + @(1..5 | ForEach-Object { "Last line $_" })
        [System.IO.File]::WriteAllText((Join-Path $run 'results/logs/Vendor_PSAppDeployToolkit_Install.log'), ($log -join "`r`n"), [System.Text.Encoding]::Unicode)
        $metadata = [ordered]@{
            SchemaVersion = 1
            Installer     = [ordered]@{
                FileName           = Split-Path -Path $InstallerPath -Leaf
                Sha256             = (Get-FileHash -LiteralPath $InstallerPath -Algorithm SHA256).Hash
                InstallerType      = $InstallerType
                Confidence         = 'None'
                InstallArguments   = '/S'
                UninstallArguments = ''
                SwitchesSource     = 'User'
            }
            App           = [ordered]@{ Name = 'Vendor Tool'; Version = '1.0'; UninstallDisplayName = 'Vendor Tool' }
            Warnings      = @()
            Tests         = @([ordered]@{
                    FinishedAt = '2026-12-12T02:00:00Z'
                    TestHost   = 'Sandbox'
                    Passed     = $false
                    Failures   = @('Install ended with exit code  (TimedOut).')
                    Runs       = @([ordered]@{ Mode = 'Test'; Passed = $false; RunPath = $run })
                })
        }
        if ($PreviousAttempts.Count -gt 0) {
            $metadata.PreviousAttempts = $PreviousAttempts
        }
        if ($AISuggestion) {
            $metadata.AISuggestion = $AISuggestion
        }
        $metadata | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $root 'silentwrap.json')
        return $root
    }
}

AfterAll {
    $env:SILENTWRAP_HOME = $savedHome
    $env:SILENTWRAP_ANTHROPIC_KEY = $savedKey
    Remove-Item -LiteralPath $fixtures -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Module -Name Silentwrap -ErrorAction SilentlyContinue
}

Describe 'Log excerpts and names sent to the AI' {
    It 'keeps the error lines and the end of a long log' {
        $text = (@(1..500 | ForEach-Object { "info $_" }) + 'Error 1603: fatal error during installation.' + @(1..400 | ForEach-Object { "more $_" })) -join "`n"
        $excerpt = InModuleScope Silentwrap -Parameters @{ Text = $text } { param($Text) Get-SWLogExcerpt -Text $Text -MaxCharacters 2000 }
        $excerpt | Should -Match 'Error 1603'
        $excerpt | Should -Match 'more 400'
        $excerpt | Should -Not -Match 'info 10\b'
        $excerpt.Length | Should -BeLessOrEqual 2010
    }

    It 'replaces user profile folders and the given names' {
        $hidden = InModuleScope Silentwrap { Hide-SWLocalIdentity -Text 'C:\Users\alice\AppData on PC-ALICE-01, C:\Users\Public stays' -Name 'PC-ALICE-01' }
        $hidden | Should -Be 'C:\Users\<user>\AppData on <name>, C:\Users\Public stays'
    }
}

Describe 'Get-SWAIFixSuggestion' {
    BeforeEach {
        $env:SILENTWRAP_HOME = Join-Path $fixtures ('home-' + [guid]::NewGuid().ToString('N'))
        $env:SILENTWRAP_ANTHROPIC_KEY = $testKey
        Set-SWAIConfiguration -Provider Anthropic | Out-Null
        $file = New-SWTestInstaller -Kind PlainExe -Directory $installers
        $output = Join-Path $fixtures ('out-' + [guid]::NewGuid().ToString('N'))
        $root = New-SWTestFailedPackage -Output $output -InstallerPath $file.FullName
    }

    It 'sends the switches tried and the test evidence, and returns a fix' {
        Mock -ModuleName Silentwrap Invoke-SWAIHttp { New-SWTestAnthropicAnswer -Json (New-SWTestFixJson) }

        $fix = Get-SWAIFixSuggestion -PackageRoot $root

        $fix.PSObject.TypeNames | Should -Contain 'Silentwrap.AISuggestion'
        $fix.Purpose | Should -Be 'Fix'
        $fix.Accepted | Should -BeTrue
        $fix.Attempt | Should -Be 1
        $fix.MaxAttempts | Should -Be 3
        $fix.InstallArguments | Should -Be '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART'
        $fix.Diagnosis | Should -Match 'licence dialog'
        $fix.PackageRoot | Should -Be (Resolve-Path -LiteralPath $root).Path
        $fix.SentEvidence.TriedSwitches[0].InstallArguments | Should -Be '/S'
        $fix.SentEvidence.TestEvidence.Install.Outcome | Should -Be 'TimedOut'
        Should -Invoke -ModuleName Silentwrap Invoke-SWAIHttp -Times 1 -Exactly -ParameterFilter {
            $content = [string]$Body.messages[0].content
            $Body.system -match 'diagnose a failed package test' -and
            $content -match '<tried_switches>' -and $content -match '<test_evidence>' -and
            $content -match 'Start-ADTProcess' -and
            $content -notmatch 'WDAGUtilityAccount' -and $content -notmatch 'SANDBOX-PC-42'
        }
    }

    It 'sends nothing with -WhatIf' {
        Mock -ModuleName Silentwrap Invoke-SWAIHttp { throw 'must not be called' }
        Get-SWAIFixSuggestion -PackageRoot $root -WhatIf | Should -BeNullOrEmpty
        Should -Invoke -ModuleName Silentwrap Invoke-SWAIHttp -Times 0 -Exactly
    }

    It 'does not accept switches that were already tested' {
        Mock -ModuleName Silentwrap Invoke-SWAIHttp { New-SWTestAnthropicAnswer -Json (New-SWTestFixJson -Install '/S' -Uninstall '') }
        $fix = Get-SWAIFixSuggestion -PackageRoot $root
        $fix.Accepted | Should -BeFalse
        ($fix.Problems -join ' ') | Should -Match 'already tested'
    }

    It 'does not accept an answer that says switches cannot fix it' {
        Mock -ModuleName Silentwrap Invoke-SWAIHttp { New-SWTestAnthropicAnswer -Json (New-SWTestFixJson -Install '' -Uninstall '' -CanFix $false) }
        $fix = Get-SWAIFixSuggestion -PackageRoot $root
        $fix.Accepted | Should -BeFalse
        $fix.Diagnosis | Should -Not -BeNullOrEmpty
    }

    It 'does not accept unsafe switches' {
        Mock -ModuleName Silentwrap Invoke-SWAIHttp { New-SWTestAnthropicAnswer -Json (New-SWTestFixJson -Install '/S & calc') }
        (Get-SWAIFixSuggestion -PackageRoot $root).Accepted | Should -BeFalse
    }

    It 'stops after three AI fixes for one package' {
        $fixAttempt = [ordered]@{ Attempt = 1; SwitchesSource = 'AI'; InstallArguments = '/A'; UninstallArguments = ''; Passed = $false; Failures = @('x'); AI = [ordered]@{ Purpose = 'Fix' } }
        $limited = New-SWTestFailedPackage -Output $output -InstallerPath $file.FullName -PreviousAttempts @($fixAttempt, $fixAttempt) -AISuggestion ([ordered]@{ Purpose = 'Fix'; RequestedAt = '2026-12-12T01:00:00Z' })
        Mock -ModuleName Silentwrap Invoke-SWAIHttp { throw 'must not be called' }
        { Get-SWAIFixSuggestion -PackageRoot $limited -ErrorAction Stop } | Should -Throw '*3 times*'
    }

    It 'does not fix an MSI package' {
        $msi = New-SWTestFailedPackage -Output $output -InstallerPath $file.FullName -InstallerType Msi
        { Get-SWAIFixSuggestion -PackageRoot $msi -ErrorAction Stop } | Should -Throw '*MSI*'
    }

    It 'has nothing to fix after a passed test' {
        $metadataPath = Join-Path $root 'silentwrap.json'
        $metadata = Get-Content -LiteralPath $metadataPath -Raw | ConvertFrom-Json
        $metadata.Tests[0].Passed = $true
        $metadata | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $metadataPath
        { Get-SWAIFixSuggestion -PackageRoot $root -ErrorAction Stop } | Should -Throw '*passed*'
    }
}

Describe 'Packaging an AI fix' {
    BeforeEach {
        $env:SILENTWRAP_HOME = Join-Path $fixtures ('home-' + [guid]::NewGuid().ToString('N'))
        $env:SILENTWRAP_ANTHROPIC_KEY = $testKey
        Set-SWAIConfiguration -Provider Anthropic | Out-Null
        Mock -ModuleName Silentwrap Invoke-SWAdtTemplate { New-SWTestPsadtTemplate -Destination $Destination -Name $Name }
        Mock -ModuleName Silentwrap Invoke-SWAIHttp { New-SWTestAnthropicAnswer -Json (New-SWTestFixJson) }
        $file = New-SWTestInstaller -Kind PlainExe -Directory $installers
        $output = Join-Path $fixtures ('out-' + [guid]::NewGuid().ToString('N'))
    }

    It 'replaces the failed package and keeps the earlier attempt on record' {
        $package = New-SWPackage -Path $file.FullName -OutputPath $output -AppName 'Vendor Tool' -AppVersion '1.0' -InstallArguments '/S'
        $run = Join-Path $package.Path 'Tests/20261212-020000'
        New-Item -ItemType Directory -Path (Join-Path $run 'results') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $run 'results/result.json') -Value '{"Install":{"ExitCode":null,"Outcome":"TimedOut"},"Failures":["Install timed out."]}'
        $metadataPath = Join-Path $package.Path 'silentwrap.json'
        $metadata = Get-Content -LiteralPath $metadataPath -Raw | ConvertFrom-Json
        $metadata | Add-Member -NotePropertyName Tests -NotePropertyValue @([ordered]@{ FinishedAt = '2026-12-12T02:00:00Z'; TestHost = 'Sandbox'; Passed = $false; Failures = @('Install timed out.'); Runs = @([ordered]@{ Mode = 'Test'; Passed = $false; RunPath = $run }) })
        $metadata | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $metadataPath

        $fix = Get-SWAIFixSuggestion -PackageRoot $package.Path
        $fixed = New-SWPackage -Path $file.FullName -OutputPath $output -AppName 'Vendor Tool' -AppVersion '1.0' -AISuggestion $fix -Force

        $fixed.Path | Should -Be $package.Path
        $new = Get-Content -LiteralPath $metadataPath -Raw | ConvertFrom-Json
        $new.Installer.SwitchesSource | Should -Be 'AI'
        $new.Installer.InstallArguments | Should -Be '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART'
        $new.AISuggestion.Purpose | Should -Be 'Fix'
        $new.AISuggestion.Attempt | Should -Be 1
        $new.AISuggestion.Diagnosis | Should -Match 'licence dialog'
        @($new.PreviousAttempts).Count | Should -Be 1
        $new.PreviousAttempts[0].InstallArguments | Should -Be '/S'
        $new.PreviousAttempts[0].SwitchesSource | Should -Be 'User'
        $new.PreviousAttempts[0].RunPaths[0] | Should -Be 'Tests/20261212-020000'
        Test-Path -LiteralPath (Join-Path $run 'results/result.json') | Should -BeTrue
        @(Get-ChildItem -LiteralPath $output -Force -Filter '.silentwrap-tests-*').Count | Should -Be 0

        { New-SWPackage -Path $file.FullName -OutputPath $output -AppName 'Vendor Tool' -AppVersion '1.0' -AISuggestion $fix -Force -ErrorAction Stop } | Should -Throw '*already been packaged*'

        $report = InModuleScope Silentwrap -Parameters @{ Metadata = $new } { param($Metadata) ConvertTo-SWReportMarkdown -Metadata $Metadata -RunResult $null -IntuneApp $null -LogFile @() }
        $report | Should -Match '## AI fix'
        $report | Should -Match 'AI fix\*\*'
        $report | Should -Match '## Earlier attempts'
        $report | Should -Match '\| 1 \| You \| `/S` \| the registered uninstaller as it is \| Failed: Install timed out\. \|'
        $report | Should -Match 'Test evidence sent'
    }
}

Describe 'Invoke-Silentwrap -AIFix' {
    BeforeEach {
        $env:SILENTWRAP_HOME = Join-Path $fixtures ('home-' + [guid]::NewGuid().ToString('N'))
        $env:SILENTWRAP_ANTHROPIC_KEY = $testKey
        Set-SWAIConfiguration -Provider Anthropic | Out-Null
        Mock -ModuleName Silentwrap Invoke-SWAdtTemplate { New-SWTestPsadtTemplate -Destination $Destination -Name $Name }
        Mock -ModuleName Silentwrap Test-SWIsWindows { $true }
        Mock -ModuleName Silentwrap Test-SWSandboxAvailable { $null }
        Mock -ModuleName Silentwrap Get-SWIntuneWinAppUtil { 'C:\cache\IntuneWinAppUtil.exe' }
        Mock -ModuleName Silentwrap Invoke-SWIntuneWinAppUtil {
            Set-Content -LiteralPath (Join-Path $OutputFolder 'Invoke-AppDeployToolkit.intunewin') -Value 'x'
            Set-Content -LiteralPath $LogPath -Value ''
            0
        }
        Mock -ModuleName Silentwrap Invoke-SWAIHttp { New-SWTestAnthropicAnswer -Json (New-SWTestFixJson) }
        $file = New-SWTestInstaller -Kind PlainExe -Directory $installers
        $output = Join-Path $fixtures ('out-' + [guid]::NewGuid().ToString('N'))
        $script:runCount = 0
        $script:askCount = 0
    }

    It 'diagnoses a failed test, retries with the fixed switches, and builds after the pass' {
        Mock -ModuleName Silentwrap Invoke-SWTestRun {
            $script:runCount++
            if ($script:runCount -eq 1) {
                New-SWTestRunResult -Passed $false -ObservedName 'Vendor Tool' -Failures @('Install ended with exit code  (TimedOut).')
            }
            else {
                New-SWTestRunResult -ObservedName 'Vendor Tool' -Publisher 'Vendor'
            }
        }

        $result = Invoke-Silentwrap -Path $file.FullName -OutputPath $output -AppName 'Vendor Tool' -AppVersion '1.0' -InstallArguments '/S' -AIFix -InformationVariable lines 6>$null

        $result.Passed | Should -BeTrue
        @($result.AIFixes).Count | Should -Be 1
        Test-Path -LiteralPath $result.IntuneWinPath | Should -BeTrue
        $text = @($lines | ForEach-Object { [string]$_.MessageData }) -join "`n"
        $text | Should -Match 'AI diagnosis: The install timed out'
        $text | Should -Match 'AI fix 1 of 3'
        $report = Get-Content -LiteralPath $result.ReportPath -Raw
        $report | Should -Match '## AI fix'
        $report | Should -Match '## Earlier attempts'
        Should -Invoke -ModuleName Silentwrap Invoke-SWAIHttp -Times 1 -Exactly
    }

    It 'stops after -AIFixAttempts and builds nothing when every test fails' {
        Mock -ModuleName Silentwrap Invoke-SWTestRun { New-SWTestRunResult -Passed $false -ObservedName 'Vendor Tool' -Failures @('Install ended with exit code 1603 (Failed).') }
        Mock -ModuleName Silentwrap Invoke-SWAIHttp {
            $script:askCount++
            New-SWTestAnthropicAnswer -Json (New-SWTestFixJson -Install ('/VERYSILENT /TRY{0}' -f $script:askCount))
        }

        $result = Invoke-Silentwrap -Path $file.FullName -OutputPath $output -AppName 'Vendor Tool' -AppVersion '1.0' -InstallArguments '/S' -AIFix -AIFixAttempts 2 -Quiet -WarningAction SilentlyContinue

        $result.Passed | Should -BeFalse
        $result.IntuneWinPath | Should -BeNullOrEmpty
        @($result.AIFixes).Count | Should -Be 2
        Should -Invoke -ModuleName Silentwrap Invoke-SWAIHttp -Times 2 -Exactly
        $metadata = Get-Content -LiteralPath (Join-Path $result.PackageRoot 'silentwrap.json') -Raw | ConvertFrom-Json
        @($metadata.PreviousAttempts).Count | Should -Be 2
        $metadata.AISuggestion.Attempt | Should -Be 2
    }

    It 'stops the loop when the AI has no new switches' {
        Mock -ModuleName Silentwrap Invoke-SWTestRun { New-SWTestRunResult -Passed $false -ObservedName 'Vendor Tool' -Failures @('The install added no visible entry.') }
        Mock -ModuleName Silentwrap Invoke-SWAIHttp { New-SWTestAnthropicAnswer -Json (New-SWTestFixJson -Install '' -Uninstall '' -CanFix $false) }

        $result = Invoke-Silentwrap -Path $file.FullName -OutputPath $output -AppName 'Vendor Tool' -AppVersion '1.0' -InstallArguments '/S' -AIFix -Quiet -WarningAction SilentlyContinue

        $result.Passed | Should -BeFalse
        Should -Invoke -ModuleName Silentwrap Invoke-SWAIHttp -Times 1 -Exactly
        Should -Invoke -ModuleName Silentwrap Invoke-SWTestRun -Times 1 -Exactly
    }

    It 'suggests -AIFix after a failed test when AI assist is set up' {
        Mock -ModuleName Silentwrap Invoke-SWTestRun { New-SWTestRunResult -Passed $false -ObservedName 'Vendor Tool' -Failures @('Install ended with exit code 1603 (Failed).') }
        Mock -ModuleName Silentwrap Invoke-SWAIHttp { throw 'must not be called' }

        $null = Invoke-Silentwrap -Path $file.FullName -OutputPath $output -AppName 'Vendor Tool' -AppVersion '1.0' -InstallArguments '/S' -InformationVariable lines -WarningAction SilentlyContinue 6>$null

        (@($lines | ForEach-Object { [string]$_.MessageData }) -join "`n") | Should -Match '-AIFix'
        Should -Invoke -ModuleName Silentwrap Invoke-SWAIHttp -Times 0 -Exactly
    }
}
