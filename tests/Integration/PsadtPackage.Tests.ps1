BeforeDiscovery {
    $onWindows = [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT
    $installers = @((Import-PowerShellDataFile -LiteralPath (Join-Path $PSScriptRoot 'RealInstallers.psd1')).Installers |
            Where-Object { $_.ExpectedType -ne 'Unknown' })
}

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../Silentwrap/Silentwrap.psd1') -Force
    . (Join-Path $PSScriptRoot 'IntegrationHelpers.ps1')
    . (Join-Path $PSScriptRoot '../TestHelpers.ps1')

    $onWindows = [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT
    $previousHome = $env:SILENTWRAP_HOME
    $env:SILENTWRAP_HOME = Join-Path $script:TestInstallerCache 'silentwrap-home'
    $output = Join-Path ([System.IO.Path]::GetTempPath()) ('silentwrap-packages-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $output | Out-Null

    if ($onWindows) {
        # PSScriptAnalyzer findings of the untouched PSADT template, to compare against.
        & (Join-Path $PSScriptRoot '../../build/Install-Dependencies.ps1') -Name 'PSScriptAnalyzer'
        $analyzerVersion = (Import-PowerShellDataFile -LiteralPath (Join-Path $PSScriptRoot '../../build/Dependencies.psd1')).PSScriptAnalyzer
        Import-Module -Name PSScriptAnalyzer -RequiredVersion $analyzerVersion

        $manifest = InModuleScope Silentwrap { Get-SWPsadtModule }
        $templateScript = Join-Path (Split-Path -Path $manifest -Parent) 'Frontend/v4/Invoke-AppDeployToolkit.ps1'
        $baseline = @{}
        foreach ($finding in @(Invoke-ScriptAnalyzer -Path $templateScript)) {
            $baseline[$finding.RuleName] = 1 + [int]$baseline[$finding.RuleName]
        }
    }
}

AfterAll {
    $env:SILENTWRAP_HOME = $previousHome
    Remove-Item -LiteralPath $output -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Module -Name Silentwrap -ErrorAction SilentlyContinue
}

Describe 'PSADT packages for real installers' -Tag 'Integration', 'Windows' {
    Context '<Name>' -ForEach $installers -Skip:(-not $onWindows) {
        BeforeAll {
            $path = Get-TestInstaller -Installer @{ Url = $Url; Sha256 = $Sha256 }
            $package = New-SWPackage -Path $path -OutputPath $output -Force
            $scriptText = [System.IO.File]::ReadAllText($package.ScriptPath)
        }

        It 'creates the package from the real PSADT template' {
            foreach ($item in @('Invoke-AppDeployToolkit.exe', 'Invoke-AppDeployToolkit.ps1', 'PSAppDeployToolkit/PSAppDeployToolkit.psd1', 'Config/config.psd1')) {
                Test-Path -LiteralPath (Join-Path $package.PackagePath $item) | Should -BeTrue -Because "a PSADT v4 package has $item"
            }
            Test-Path -LiteralPath $package.InstallerFile | Should -BeTrue
        }

        It 'writes a script that parses without errors' {
            $errors = $null
            [void][System.Management.Automation.Language.Parser]::ParseInput($scriptText, [ref]$null, [ref]$errors)
            $errors | Should -BeNullOrEmpty
        }

        It 'fills in the app details' {
            $values = Get-SWTestSessionValue -ScriptText $scriptText
            $values.AppName | Should -Not -BeNullOrEmpty
            $values.AppVersion | Should -Not -BeNullOrEmpty
            $values.AppScriptAuthor | Should -Be 'Silentwrap'
        }

        It 'installs with the command for <ExpectedType>' {
            $expected = 'Start-ADTProcess'
            if ($ExpectedType -eq 'Msi') {
                $expected = 'Start-ADTMsiProcess'
            }
            (Get-SWTestCommandCall -ScriptText $scriptText -FunctionName 'Install-ADTDeployment').Name | Should -Contain $expected
            (Get-SWTestCommandCall -ScriptText $scriptText -FunctionName 'Install-ADTDeployment').Name | Should -Not -Contain 'Show-ADTInstallationPrompt'
        }

        It 'adds no PSScriptAnalyzer findings to the PSADT template' {
            $added = foreach ($group in @(Invoke-ScriptAnalyzer -Path $package.ScriptPath) | Group-Object -Property RuleName) {
                if ($group.Count -gt [int]$baseline[$group.Name]) {
                    '{0} ({1} in the template, {2} now): {3}' -f $group.Name, [int]$baseline[$group.Name], $group.Count, ($group.Group | ForEach-Object { "line $($_.Line)" }) -join ', '
                }
            }
            $added | Should -BeNullOrEmpty
        }

        It 'contains a PSADT module that loads' {
            $moduleManifest = Join-Path $package.PackagePath 'PSAppDeployToolkit/PSAppDeployToolkit.psd1'
            $shell = (Get-Process -Id $PID).Path
            $version = & $shell -NoProfile -NonInteractive -Command "Import-Module -Name '$moduleManifest' -ErrorAction Stop; (Get-Module -Name PSAppDeployToolkit).Version.ToString()"

            $LASTEXITCODE | Should -Be 0
            $version | Should -Be '4.1.8'
        }

        It 'prints the generated deployment code for the CI log' {
            $metadata = Get-Content -LiteralPath (Join-Path $package.Path 'silentwrap.json') -Raw | ConvertFrom-Json
            foreach ($task in @('Install', 'Uninstall', 'Repair')) {
                Write-Host "[$task]"
                $metadata.Deployment.$task | ForEach-Object { Write-Host "    $_" }
            }
        }
    }
}
