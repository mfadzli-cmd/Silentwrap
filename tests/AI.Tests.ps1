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
        param([string]$Json, [string]$StopReason = 'end_turn')
        [pscustomobject]@{
            model       = 'claude-opus-5-5'
            stop_reason = $StopReason
            content     = @(
                [pscustomobject]@{ type = 'server_tool_use'; name = 'web_search' }
                [pscustomobject]@{ type = 'text'; text = 'The vendor documents these switches.'; citations = @([pscustomobject]@{ url = 'https://vendor.example/cited' }) }
                [pscustomobject]@{ type = 'text'; text = ("Result:`n``````json`n{0}`n``````" -f $Json); citations = $null }
            )
        }
    }

    $goodJson = '{"found":true,"installerTechnology":"Inno Setup","installArguments":"/VERYSILENT /SUPPRESSMSGBOXES /NORESTART","uninstallArguments":"/VERYSILENT /NORESTART","confidence":"High","reasoning":"The vendor deployment guide lists these.","sources":[{"title":"Deployment guide","url":"https://vendor.example/deploy"}]}'
}

AfterAll {
    $env:SILENTWRAP_HOME = $savedHome
    $env:SILENTWRAP_ANTHROPIC_KEY = $savedKey
    Remove-Item -LiteralPath $fixtures -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Module -Name Silentwrap -ErrorAction SilentlyContinue
}

Describe 'Get-SWAIConfiguration and Set-SWAIConfiguration' {
    BeforeEach {
        $env:SILENTWRAP_HOME = Join-Path $fixtures ('home-' + [guid]::NewGuid().ToString('N'))
        $env:SILENTWRAP_ANTHROPIC_KEY = $null
    }

    It 'is off by default' {
        $configuration = Get-SWAIConfiguration
        $configuration.Enabled | Should -BeFalse
        $configuration.Provider | Should -Be 'None'
    }

    It 'uses the provider''s default model and a key from the environment' {
        $env:SILENTWRAP_ANTHROPIC_KEY = $testKey
        $configuration = Set-SWAIConfiguration -Provider Anthropic
        $configuration.Enabled | Should -BeTrue
        $configuration.Model | Should -Be 'claude-opus-5-5'
        $configuration.KeySource | Should -Match 'SILENTWRAP_ANTHROPIC_KEY'
        ($configuration | Format-List * | Out-String) | Should -Not -Match $testKey
    }

    It 'is not enabled without a key' {
        $configuration = Set-SWAIConfiguration -Provider OpenAI
        $configuration.Enabled | Should -BeFalse
        $configuration.HasKey | Should -BeFalse
    }

    It 'needs an endpoint and deployment for Azure OpenAI' {
        { Set-SWAIConfiguration -Provider AzureOpenAI -Model 'my-deployment' -ErrorAction Stop } | Should -Throw '*Endpoint*'
        { Set-SWAIConfiguration -Provider AzureOpenAI -Endpoint 'https://contoso.openai.azure.com' -ErrorAction Stop } | Should -Throw '*deployment*'
    }

    It 'never writes the key to settings.json' {
        $env:SILENTWRAP_ANTHROPIC_KEY = $testKey
        Set-SWAIConfiguration -Provider Anthropic -Model 'claude-sonnet-5-5' -WebSearch $false | Out-Null
        $text = Get-Content -LiteralPath (Join-Path $env:SILENTWRAP_HOME 'settings.json') -Raw
        $text | Should -Match 'claude-sonnet-5-5'
        $text | Should -Not -Match $testKey
        (Get-SWAIConfiguration).WebSearch | Should -BeFalse
    }

    It 'saves the key encrypted for the Windows user and reads it back' -Skip:(-not ($IsWindows -or $PSVersionTable.PSEdition -eq 'Desktop')) {
        $secure = ConvertTo-SecureString -String $testKey -AsPlainText -Force
        Set-SWAIConfiguration -Provider Anthropic -ApiKey $secure | Out-Null
        $file = Join-Path $env:SILENTWRAP_HOME 'keys/anthropic.key'
        Test-Path -LiteralPath $file | Should -BeTrue
        Get-Content -LiteralPath $file -Raw | Should -Not -Match $testKey
        $key = InModuleScope Silentwrap { Get-SWAIKey -Provider Anthropic }
        $key.Key | Should -Be $testKey
        $key.Source | Should -Match 'DPAPI'

        Set-SWAIConfiguration -Provider Anthropic -RemoveKey | Out-Null
        Test-Path -LiteralPath $file | Should -BeFalse
    }

    It 'uses Google Gemini with its default model and a key from the environment' {
        $env:SILENTWRAP_GEMINI_KEY = 'AIzaTest0123456789abcdefghijklmn'
        try {
            $configuration = Set-SWAIConfiguration -Provider Gemini
            $configuration.Enabled | Should -BeTrue
            $configuration.ProviderName | Should -Be 'Google Gemini'
            $configuration.Model | Should -Be 'gemini-4-argon'
            $configuration.KeySource | Should -Match 'SILENTWRAP_GEMINI_KEY'
        }
        finally {
            $env:SILENTWRAP_GEMINI_KEY = $null
        }
    }

    It 'refuses a key pasted under the wrong provider' {
        $secure = ConvertTo-SecureString -String 'AIzaTest0123456789abcdefghijklmn' -AsPlainText -Force
        { Set-SWAIConfiguration -Provider Anthropic -ApiKey $secure -ErrorAction Stop } | Should -Throw '*key for Google Gemini, not for Anthropic*-Provider Gemini*'
        (Get-SWAIConfiguration).Provider | Should -Be 'None'
    }

    It 'turns AI assist off' {
        $env:SILENTWRAP_ANTHROPIC_KEY = $testKey
        Set-SWAIConfiguration -Provider Anthropic | Out-Null
        (Set-SWAIConfiguration -Provider None).Enabled | Should -BeFalse
    }
}

Describe 'Test-SWAISuggestion' {
    It 'accepts <Arguments>' -ForEach @(
        @{ Arguments = '/S' }
        @{ Arguments = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /RESTARTAPPLICATIONS' }
        @{ Arguments = '/s /v"/qn REBOOT=ReallySuppress"' }
        @{ Arguments = '/quiet /norestart' }
        @{ Arguments = '-q -overwrite' }
    ) {
        $problems = @(InModuleScope Silentwrap -Parameters @{ Arguments = $Arguments } { Test-SWAISuggestion -InstallArguments $Arguments -UninstallArguments '/S' })
        $problems | Should -BeNullOrEmpty
    }

    It 'rejects <Arguments> because it <Reason>' -ForEach @(
        @{ Arguments = '/S & calc.exe'; Reason = 'chains' }
        @{ Arguments = '/S | more'; Reason = 'chains' }
        @{ Arguments = '/S > out.txt'; Reason = 'chains' }
        @{ Arguments = '/S $(Get-Process)'; Reason = 'PowerShell' }
        @{ Arguments = '/S %TEMP%\x'; Reason = 'environment variable' }
        @{ Arguments = 'cmd /c setup.exe'; Reason = 'another program' }
        @{ Arguments = '/S powershell.exe -enc AAA'; Reason = 'another program' }
        @{ Arguments = '/S /script=run.ps1'; Reason = 'script file' }
        @{ Arguments = '/S /config=https://evil.example/c'; Reason = 'URL' }
        @{ Arguments = '/S /D=C:\Program Files\App'; Reason = 'path outside' }
        @{ Arguments = '/S /log=\\server\share\x'; Reason = 'path outside' }
        @{ Arguments = '/S /f1=..\..\x.iss'; Reason = 'path outside' }
        @{ Arguments = '/quiet /forcerestart'; Reason = 'restart' }
        @{ Arguments = '/qn REBOOT=Force'; Reason = 'restart' }
        @{ Arguments = "/S`r`n/evil"; Reason = 'line break' }
    ) {
        $problems = @(InModuleScope Silentwrap -Parameters @{ Arguments = $Arguments } { Test-SWAISuggestion -InstallArguments $Arguments -UninstallArguments '' })
        ($problems -join ' ') | Should -Match $Reason
    }

    It 'checks the uninstall switches too' {
        $problems = @(InModuleScope Silentwrap { Test-SWAISuggestion -InstallArguments '/S' -UninstallArguments '/S && del x' })
        ($problems -join ' ') | Should -Match 'uninstall'
    }

    It 'rejects empty install switches' {
        $problems = @(InModuleScope Silentwrap { Test-SWAISuggestion -InstallArguments '' -UninstallArguments '/S' })
        ($problems -join ' ') | Should -Match 'empty'
    }
}

Describe 'ConvertFrom-SWAIAnswer' {
    It 'reads the last JSON code block' {
        $parsed = InModuleScope Silentwrap {
            ConvertFrom-SWAIAnswer -Text ("Example: ``````json`n{`"installArguments`": `"old`"}`n``````  Final:`n``````json`n{`"found`": true, `"installArguments`": `"/S`"}`n``````")
        }
        $parsed.installArguments | Should -Be '/S'
    }

    It 'reads bare JSON' {
        $parsed = InModuleScope Silentwrap { ConvertFrom-SWAIAnswer -Text 'Answer: {"found": false, "installArguments": ""}' }
        $parsed.found | Should -BeFalse
    }

    It 'returns nothing when there is no JSON result' {
        InModuleScope Silentwrap { ConvertFrom-SWAIAnswer -Text 'I could not find anything. {not json}' } | Should -BeNullOrEmpty
    }
}

Describe 'Invoke-SWAIRequest' {
    It 'calls the Anthropic Messages API with web search and fallbacks, and collects cited sources' {
        $result = InModuleScope Silentwrap -Parameters @{ Answer = (New-SWTestAnthropicAnswer -Json $goodJson) } {
            $script:testAnswer = $Answer
            Mock Invoke-SWAIHttp { $script:testAnswer }
            $configuration = [pscustomobject]@{ Provider = 'Anthropic'; Model = 'claude-opus-5-5'; Endpoint = ''; WebSearch = $true }
            $answer = Invoke-SWAIRequest -Configuration $configuration -Key 'k' -System 'skill' -Prompt 'facts'
            Should -Invoke Invoke-SWAIHttp -Times 1 -Exactly -ParameterFilter {
                $Uri -eq 'https://api.anthropic.com/v1/messages' -and $Headers['x-api-key'] -eq 'k' -and
                $Headers['anthropic-version'] -eq '2026-10-21' -and $Body.model -eq 'claude-opus-5-5' -and
                $Body.tools[0].type -eq 'web_search_20260318' -and $Body.system -eq 'skill' -and $Body.fallbacks -eq 'default'
            }
            $answer
        }
        $result.Text | Should -Match 'installArguments'
        $result.Sources | Should -Contain 'https://vendor.example/cited'
    }

    It 'resumes a paused Anthropic turn' {
        $calls = InModuleScope Silentwrap -Parameters @{ Paused = (New-SWTestAnthropicAnswer -Json '{}' -StopReason 'pause_turn'); Final = (New-SWTestAnthropicAnswer -Json $goodJson) } {
            $script:answers = @($Paused, $Final)
            $script:call = 0
            Mock Invoke-SWAIHttp { $script:answers[$script:call++] }
            $configuration = [pscustomobject]@{ Provider = 'Anthropic'; Model = 'claude-opus-5-5'; Endpoint = ''; WebSearch = $true }
            Invoke-SWAIRequest -Configuration $configuration -Key 'k' -System 's' -Prompt 'p' | Out-Null
            $script:call
        }
        $calls | Should -Be 2
    }

    It 'calls the Azure OpenAI v1 Responses API with the api-key header' {
        $result = InModuleScope Silentwrap {
            Mock Invoke-SWAIHttp {
                [pscustomobject]@{
                    model  = 'my-deployment'
                    status = 'completed'
                    output = @(
                        [pscustomobject]@{ type = 'web_search_call' }
                        [pscustomobject]@{ type = 'message'; content = @([pscustomobject]@{ type = 'output_text'; text = '{"found":false,"installArguments":""}'; annotations = @([pscustomobject]@{ type = 'url_citation'; url = 'https://docs.example/a' }) }) }
                    )
                }
            }
            $configuration = [pscustomobject]@{ Provider = 'AzureOpenAI'; Model = 'my-deployment'; Endpoint = 'https://contoso.openai.azure.com/'; WebSearch = $true }
            $answer = Invoke-SWAIRequest -Configuration $configuration -Key 'k' -System 's' -Prompt 'p'
            Should -Invoke Invoke-SWAIHttp -Times 1 -Exactly -ParameterFilter {
                $Uri -eq 'https://contoso.openai.azure.com/openai/v1/responses' -and $Headers['api-key'] -eq 'k' -and $Body.model -eq 'my-deployment' -and $Body.tools[0].type -eq 'web_search'
            }
            $answer
        }
        $result.Sources | Should -Contain 'https://docs.example/a'
    }

    It 'calls the OpenAI Responses API with a bearer token' {
        InModuleScope Silentwrap {
            Mock Invoke-SWAIHttp { [pscustomobject]@{ model = 'm'; status = 'completed'; output = @([pscustomobject]@{ type = 'message'; content = @([pscustomobject]@{ type = 'output_text'; text = 'x'; annotations = @() }) }) } }
            $configuration = [pscustomobject]@{ Provider = 'OpenAI'; Model = 'm'; Endpoint = ''; WebSearch = $false }
            Invoke-SWAIRequest -Configuration $configuration -Key 'k' -System 's' -Prompt 'p' | Out-Null
            Should -Invoke Invoke-SWAIHttp -Times 1 -Exactly -ParameterFilter {
                $Uri -eq 'https://api.openai.com/v1/responses' -and $Headers['Authorization'] -eq 'Bearer k' -and -not $Body.Contains('tools')
            }
        }
    }

    It 'calls Gemini generateContent with Google Search grounding, and collects its sources' {
        $result = InModuleScope Silentwrap {
            Mock Invoke-SWAIHttp {
                [pscustomobject]@{
                    modelVersion = 'gemini-4-argon'
                    candidates   = @([pscustomobject]@{
                            finishReason      = 'STOP'
                            content           = [pscustomobject]@{ role = 'model'; parts = @(
                                    [pscustomobject]@{ text = 'thinking'; thought = $true }
                                    [pscustomobject]@{ text = '{"found":true,"installArguments":"/S"}' }
                                ) }
                            groundingMetadata = [pscustomobject]@{ groundingChunks = @([pscustomobject]@{ web = [pscustomobject]@{ uri = 'https://docs.example/vlc'; title = 'example' } }) }
                        })
                }
            }
            $configuration = [pscustomobject]@{ Provider = 'Gemini'; Model = 'gemini-4-argon'; Endpoint = ''; WebSearch = $true }
            $answer = Invoke-SWAIRequest -Configuration $configuration -Key 'k' -System 's' -Prompt 'p'
            Should -Invoke Invoke-SWAIHttp -Times 1 -Exactly -ParameterFilter {
                $Uri -eq 'https://generativelanguage.googleapis.com/v1beta/models/gemini-4-argon:generateContent' -and
                $Headers['x-goog-api-key'] -eq 'k' -and $Body.systemInstruction.parts[0].text -eq 's' -and
                $Body.contents[0].parts[0].text -eq 'p' -and $Body.tools[0].ContainsKey('google_search')
            }
            $answer
        }
        $result.Text | Should -BeExactly '{"found":true,"installArguments":"/S"}'
        $result.Model | Should -Be 'gemini-4-argon'
        $result.Sources | Should -Contain 'https://docs.example/vlc'
    }

    It 'reports a Gemini answer that was blocked' {
        InModuleScope Silentwrap {
            Mock Invoke-SWAIHttp { [pscustomobject]@{ promptFeedback = [pscustomobject]@{ blockReason = 'SAFETY' } } }
            $configuration = [pscustomobject]@{ Provider = 'Gemini'; Model = 'gemini-4-argon'; Endpoint = ''; WebSearch = $false }
            { Invoke-SWAIRequest -Configuration $configuration -Key 'k' -System 's' -Prompt 'p' } | Should -Throw '*declined*SAFETY*'
            Should -Invoke Invoke-SWAIHttp -Times 1 -Exactly -ParameterFilter { -not $Body.Contains('tools') }
        }
    }

    It 'redacts a Google API key' {
        InModuleScope Silentwrap { Hide-SWSecret -Text 'bad key AIzaSyA1234567890abcdefghijklmnop' -Secret '' } | Should -Be 'bad key [redacted]'
    }

    It 'guesses the provider of <Key>' -ForEach @(
        @{ Key = 'sk-ant-api03-abc'; Provider = 'Anthropic' }
        @{ Key = 'sk-proj-abc'; Provider = 'OpenAI' }
        @{ Key = ' AIzaSyAbc'; Provider = 'Gemini' }
        @{ Key = '0123456789abcdef'; Provider = $null }
    ) {
        InModuleScope Silentwrap -Parameters @{ Key = $Key } { Get-SWAIKeyProvider -Key $Key } | Should -Be $Provider
    }

    It 'keeps the key out of error messages' {
        $message = InModuleScope Silentwrap -Parameters @{ Key = $testKey } {
            $script:testKey = $Key
            Mock Invoke-SWAIHttp { throw "Invalid key $script:testKey" }
            $configuration = [pscustomobject]@{ Provider = 'Anthropic'; Model = 'claude-opus-5-5'; Endpoint = ''; WebSearch = $false }
            try {
                Invoke-SWAIRequest -Configuration $configuration -Key $Key -System 's' -Prompt 'p'
            }
            catch {
                $_.Exception.Message
            }
        }
        $message | Should -Match 'redacted'
        $message | Should -Not -Match $testKey
    }

    It 'reports a refusal' {
        InModuleScope Silentwrap {
            Mock Invoke-SWAIHttp { [pscustomobject]@{ model = 'claude-opus-5-5'; stop_reason = 'refusal'; content = @() } }
            $configuration = [pscustomobject]@{ Provider = 'Anthropic'; Model = 'claude-opus-5-5'; Endpoint = ''; WebSearch = $false }
            { Invoke-SWAIRequest -Configuration $configuration -Key 'k' -System 's' -Prompt 'p' } | Should -Throw '*declined*'
        }
    }
}

Describe 'Get-SWAISuggestion' {
    BeforeEach {
        $env:SILENTWRAP_HOME = Join-Path $fixtures ('home-' + [guid]::NewGuid().ToString('N'))
        $env:SILENTWRAP_ANTHROPIC_KEY = $testKey
        Set-SWAIConfiguration -Provider Anthropic | Out-Null
        $file = New-SWTestInstaller -Kind PlainExe -Directory $installers
    }

    It 'returns accepted switches with the sources, and what was sent' {
        Mock -ModuleName Silentwrap Invoke-SWAIHttp { New-SWTestAnthropicAnswer -Json $goodJson }

        $suggestion = Get-SWAISuggestion -Path $file.FullName

        $suggestion.PSObject.TypeNames | Should -Contain 'Silentwrap.AISuggestion'
        $suggestion.Accepted | Should -BeTrue
        $suggestion.InstallArguments | Should -Be '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART'
        $suggestion.UninstallArguments | Should -Be '/VERYSILENT /NORESTART'
        $suggestion.Confidence | Should -Be 'High'
        $suggestion.Sources.Url | Should -Contain 'https://vendor.example/deploy'
        $suggestion.Sources.Url | Should -Contain 'https://vendor.example/cited'
        $suggestion.SentFacts.FileName | Should -Be $file.Name
        $suggestion.InstallerSha256 | Should -Be (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
        Should -Invoke -ModuleName Silentwrap Invoke-SWAIHttp -Times 1 -Exactly -ParameterFilter {
            $Body.messages[0].content -match '<installer_facts>' -and $Body.system -match 'Silentwrap skill'
        }
    }

    It 'sends nothing with -WhatIf' {
        Mock -ModuleName Silentwrap Invoke-SWAIHttp { throw 'must not be called' }
        Get-SWAISuggestion -Path $file.FullName -WhatIf | Should -BeNullOrEmpty
        Should -Invoke -ModuleName Silentwrap Invoke-SWAIHttp -Times 0 -Exactly
    }

    It 'does not accept unsafe switches' {
        Mock -ModuleName Silentwrap Invoke-SWAIHttp { New-SWTestAnthropicAnswer -Json '{"found":true,"installArguments":"/S & powershell -enc AAA","uninstallArguments":"","confidence":"High","reasoning":"","sources":[]}' }
        $suggestion = Get-SWAISuggestion -Path $file.FullName
        $suggestion.Accepted | Should -BeFalse
        ($suggestion.Problems -join ' ') | Should -Match 'chains'
    }

    It 'does not accept an answer that found nothing' {
        Mock -ModuleName Silentwrap Invoke-SWAIHttp { New-SWTestAnthropicAnswer -Json '{"found":false,"installArguments":"","uninstallArguments":"","confidence":"Low","reasoning":"Try /?.","sources":[]}' }
        $suggestion = Get-SWAISuggestion -Path $file.FullName
        $suggestion.Accepted | Should -BeFalse
        $suggestion.Reasoning | Should -Be 'Try /?.'
    }

    It 'says how to turn AI assist on when it is off' {
        Set-SWAIConfiguration -Provider None | Out-Null
        { Get-SWAISuggestion -Path $file.FullName -ErrorAction Stop } | Should -Throw '*Set-SWAIConfiguration*'
    }

    It 'says how to add a key when there is none' {
        $env:SILENTWRAP_ANTHROPIC_KEY = $null
        { Get-SWAISuggestion -Path $file.FullName -ErrorAction Stop } | Should -Throw '*API key*'
    }
}

Describe 'Packaging with an AI suggestion' {
    BeforeEach {
        $env:SILENTWRAP_HOME = Join-Path $fixtures ('home-' + [guid]::NewGuid().ToString('N'))
        $env:SILENTWRAP_ANTHROPIC_KEY = $testKey
        Set-SWAIConfiguration -Provider Anthropic | Out-Null
        Mock -ModuleName Silentwrap Invoke-SWAdtTemplate { New-SWTestPsadtTemplate -Destination $Destination -Name $Name }
        Mock -ModuleName Silentwrap Invoke-SWAIHttp { New-SWTestAnthropicAnswer -Json $goodJson }
        $file = New-SWTestInstaller -Kind PlainExe -Directory $installers
        $output = Join-Path $fixtures ('out-' + [guid]::NewGuid().ToString('N'))
    }

    It 'labels the switches as AI-suggested in the package' {
        $suggestion = Get-SWAISuggestion -Path $file.FullName

        $package = New-SWPackage -Path $file.FullName -OutputPath $output -AppName 'Vendor Tool' -AppVersion '1.0' -AISuggestion $suggestion

        $metadata = Get-Content -LiteralPath (Join-Path $package.Path 'silentwrap.json') -Raw | ConvertFrom-Json
        $metadata.Installer.SwitchesSource | Should -Be 'AI'
        $metadata.Installer.InstallArguments | Should -Be '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART'
        $metadata.AISuggestion.Provider | Should -Be 'Anthropic'
        $metadata.AISuggestion.Model | Should -Be 'claude-opus-5-5'
        $metadata.AISuggestion.Sources[0].Url | Should -Be 'https://vendor.example/deploy'
        $metadata.AISuggestion.SentFacts.FileName | Should -Be $file.Name
        ($metadata.Warnings -join ' ') | Should -Match 'suggested by AI'
        (Get-Content -LiteralPath (Join-Path $package.Path 'silentwrap.json') -Raw) | Should -Not -Match $testKey
    }

    It 'refuses a suggestion for another file' {
        $suggestion = Get-SWAISuggestion -Path $file.FullName
        $suggestion.InstallerSha256 = 'ABC'
        { New-SWPackage -Path $file.FullName -OutputPath $output -AppVersion '1.0' -AISuggestion $suggestion -ErrorAction Stop } | Should -Throw '*different installer*'
    }

    It 'checks a suggestion again before using it' {
        $suggestion = Get-SWAISuggestion -Path $file.FullName
        $suggestion.InstallArguments = '/S & calc'
        { New-SWPackage -Path $file.FullName -OutputPath $output -AppVersion '1.0' -AISuggestion $suggestion -ErrorAction Stop } | Should -Throw '*chains*'
    }

    It 'asks the AI and proves its switches with Invoke-Silentwrap -AIAssist' {
        Mock -ModuleName Silentwrap Test-SWIsWindows { $true }
        Mock -ModuleName Silentwrap Test-SWSandboxAvailable { $null }
        Mock -ModuleName Silentwrap Invoke-SWTestRun { New-SWTestRunResult -ObservedName 'Vendor Tool' -DisplayVersion '1.0' -Publisher 'Vendor' }
        Mock -ModuleName Silentwrap Get-SWIntuneWinAppUtil { 'C:\cache\IntuneWinAppUtil.exe' }
        Mock -ModuleName Silentwrap Invoke-SWIntuneWinAppUtil {
            Set-Content -LiteralPath (Join-Path $OutputFolder 'Invoke-AppDeployToolkit.intunewin') -Value 'x'
            Set-Content -LiteralPath $LogPath -Value ''
            0
        }

        $result = Invoke-Silentwrap -Path $file.FullName -OutputPath $output -AppName 'Vendor Tool' -AppVersion '1.0' -AIAssist -Quiet

        $result.Passed | Should -BeTrue
        $report = Get-Content -LiteralPath $result.ReportPath -Raw
        $report | Should -Match 'AI-suggested'
        $report | Should -Match '## AI suggestion'
        $report | Should -Match '<https://vendor.example/deploy>'
        $report | Should -Match 'What was sent to the AI provider'
        Should -Invoke -ModuleName Silentwrap Invoke-SWAIHttp -Times 1 -Exactly
    }

    It 'stops with Invoke-Silentwrap -AIAssist when the AI finds nothing' {
        Mock -ModuleName Silentwrap Invoke-SWAIHttp { New-SWTestAnthropicAnswer -Json '{"found":false,"installArguments":"","uninstallArguments":"","confidence":"Low","reasoning":"No documentation.","sources":[]}' }
        { Invoke-Silentwrap -Path $file.FullName -OutputPath $output -AppVersion '1.0' -AIAssist -Quiet -ErrorAction Stop } | Should -Throw '*no usable switches*'
        Test-Path -LiteralPath $output | Should -BeFalse
    }
}
