BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../Silentwrap/Silentwrap.psd1') -Force

    $fixtures = Join-Path ([System.IO.Path]::GetTempPath()) ('silentwrap-tests-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $fixtures | Out-Null
    $savedHome = $env:SILENTWRAP_HOME

    function New-SWTestMetadata {
        param(
            [string]$Folder,
            [string]$Name,
            [string]$CreatedAt,
            [object[]]$Tests = @(),
            [switch]$WithIntuneWin,
            [switch]$WithReport
        )
        New-Item -ItemType Directory -Path $Folder -Force | Out-Null
        $metadata = [ordered]@{
            SchemaVersion = 1
            CreatedAt     = $CreatedAt
            Installer     = @{ InstallerType = 'Nsis' }
            App           = @{ Name = $Name; Version = '1.0' }
            Tests         = $Tests
        }
        if ($WithIntuneWin) {
            $metadata.IntuneWin = @{ FileName = "$Name.intunewin" }
            New-Item -ItemType Directory -Path (Join-Path $Folder 'Output') -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $Folder "Output/$Name.intunewin") -Value 'x'
        }
        if ($WithReport) {
            Set-Content -LiteralPath (Join-Path $Folder 'report.md') -Value '# report'
        }
        Set-Content -LiteralPath (Join-Path $Folder 'silentwrap.json') -Value ($metadata | ConvertTo-Json -Depth 6)
    }
}

AfterAll {
    $env:SILENTWRAP_HOME = $savedHome
    Remove-Item -LiteralPath $fixtures -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Module -Name Silentwrap -ErrorAction SilentlyContinue
}

Describe 'Get-SWSetting and Set-SWSetting' {
    BeforeEach {
        $env:SILENTWRAP_HOME = Join-Path $fixtures ('home-' + [guid]::NewGuid().ToString('N'))
    }

    It 'gives the defaults when there is no settings file' {
        $settings = InModuleScope Silentwrap { Get-SWSetting }
        $settings.OutputPath | Should -Be ''
        $settings.TestHost | Should -Be 'Sandbox'
        $settings.TimeoutMinutes | Should -Be 30
        $settings.AllowNetwork | Should -BeFalse
    }

    It 'saves and reads the settings back' {
        InModuleScope Silentwrap {
            $settings = Get-SWSetting
            $settings.OutputPath = 'C:\Packages'
            $settings.TestHost = 'Local'
            $settings.TimeoutMinutes = 45
            $settings.AllowNetwork = $true
            Set-SWSetting -Setting $settings
        }
        $settings = InModuleScope Silentwrap { Get-SWSetting }
        $settings.OutputPath | Should -Be 'C:\Packages'
        $settings.TestHost | Should -Be 'Local'
        $settings.TimeoutMinutes | Should -Be 45
        $settings.AllowNetwork | Should -BeTrue
    }

    It 'saves only the known settings' {
        InModuleScope Silentwrap {
            $settings = Get-SWSetting
            $settings.ApiKey = 'sk-must-never-be-saved'
            Set-SWSetting -Setting $settings
        }
        Get-Content -LiteralPath (Join-Path $env:SILENTWRAP_HOME 'settings.json') -Raw | Should -Not -Match 'sk-must-never-be-saved'
    }

    It 'ignores values that are not valid' {
        New-Item -ItemType Directory -Path $env:SILENTWRAP_HOME | Out-Null
        Set-Content -LiteralPath (Join-Path $env:SILENTWRAP_HOME 'settings.json') -Value '{ "TestHost": "Elsewhere", "TimeoutMinutes": 9999, "OutputPath": "D:\\Out" }'
        $settings = InModuleScope Silentwrap { Get-SWSetting }
        $settings.TestHost | Should -Be 'Sandbox'
        $settings.TimeoutMinutes | Should -Be 30
        $settings.OutputPath | Should -Be 'D:\Out'
    }

    It 'gives the defaults when the file is not JSON' {
        New-Item -ItemType Directory -Path $env:SILENTWRAP_HOME | Out-Null
        Set-Content -LiteralPath (Join-Path $env:SILENTWRAP_HOME 'settings.json') -Value 'not json'
        $settings = InModuleScope Silentwrap { Get-SWSetting }
        $settings.TestHost | Should -Be 'Sandbox'
    }
}

Describe 'ConvertTo-SWGuiRunParameter' {
    BeforeAll {
        $nsis = [pscustomobject]@{
            Path = 'C:\Installers\setup.exe'; InstallerType = 'Nsis'; ProductName = 'Contoso Editor'; Publisher = 'Contoso'
            ProductVersion = '3.2.1'; InstallArguments = '/S'; UninstallArguments = '/S'
        }
        $unknown = [pscustomobject]@{
            Path = 'C:\Installers\vendor.exe'; InstallerType = 'Unknown'; ProductName = 'vendor'; Publisher = $null
            ProductVersion = $null; InstallArguments = $null; UninstallArguments = $null
        }
        $msi = [pscustomobject]@{
            Path = 'C:\Installers\app.msi'; InstallerType = 'Msi'; ProductName = 'App'; Publisher = 'Fabrikam'
            ProductVersion = '2.0'; InstallArguments = '/qn'; UninstallArguments = '/qn'
        }
    }

    It 'passes only the path and output folder when nothing was changed' {
        $form = @{
            OutputPath = 'C:\Packages'; AppName = 'Contoso Editor'; AppVendor = 'Contoso'; AppVersion = '3.2.1'
            InstallArguments = '/S'; UninstallArguments = '/S'
        }
        $parameters = InModuleScope Silentwrap -Parameters @{ Info = $nsis; Form = $form } { ConvertTo-SWGuiRunParameter -InstallerInfo $Info -Form $Form }
        $parameters.Path | Should -Be 'C:\Installers\setup.exe'
        $parameters.OutputPath | Should -Be 'C:\Packages'
        @($parameters.Keys | Where-Object { $_ -in @('AppName', 'AppVendor', 'AppVersion', 'InstallArguments', 'UninstallArguments') }) | Should -BeNullOrEmpty
    }

    It 'passes the values that were changed' {
        $form = @{
            OutputPath = ' C:\Packages '; AppName = 'Contoso Editor Pro'; AppVendor = 'Contoso'; AppVersion = '3.2.1'
            InstallArguments = '/S /D=C:\Contoso'; UninstallArguments = ''; TestHost = 'Local'; TimeoutMinutes = '45'
            AllowNetwork = $true; Force = $true
        }
        $parameters = InModuleScope Silentwrap -Parameters @{ Info = $nsis; Form = $form } { ConvertTo-SWGuiRunParameter -InstallerInfo $Info -Form $Form }
        $parameters.OutputPath | Should -Be 'C:\Packages'
        $parameters.AppName | Should -Be 'Contoso Editor Pro'
        $parameters.ContainsKey('AppVendor') | Should -BeFalse
        $parameters.InstallArguments | Should -Be '/S /D=C:\Contoso'
        $parameters.ContainsKey('UninstallArguments') | Should -BeTrue
        $parameters.UninstallArguments | Should -Be ''
        $parameters.TestHost | Should -Be 'Local'
        $parameters.TimeoutMinutes | Should -Be 45
        $parameters.AllowNetwork | Should -BeTrue
        $parameters.Force | Should -BeTrue
    }

    It 'needs install switches for an installer it does not recognise' {
        $parameters = InModuleScope Silentwrap -Parameters @{ Info = $unknown } {
            ConvertTo-SWGuiRunParameter -InstallerInfo $Info -Form @{ OutputPath = 'C:\Packages'; InstallArguments = ' ' } -ErrorAction SilentlyContinue -ErrorVariable problems
            $problems | Should -Not -BeNullOrEmpty
        }
        $parameters | Should -BeNullOrEmpty
    }

    It 'passes the switches given for an installer it does not recognise' {
        $parameters = InModuleScope Silentwrap -Parameters @{ Info = $unknown } {
            ConvertTo-SWGuiRunParameter -InstallerInfo $Info -Form @{ OutputPath = 'C:\Packages'; InstallArguments = '-silent'; UninstallArguments = '' }
        }
        $parameters.InstallArguments | Should -Be '-silent'
        $parameters.ContainsKey('UninstallArguments') | Should -BeFalse
    }

    It 'refuses to clear the detected install switches' {
        $parameters = InModuleScope Silentwrap -Parameters @{ Info = $nsis } {
            ConvertTo-SWGuiRunParameter -InstallerInfo $Info -Form @{ OutputPath = 'C:\Packages'; InstallArguments = ''; UninstallArguments = '/S' } -ErrorAction SilentlyContinue
        }
        $parameters | Should -BeNullOrEmpty
    }

    It 'never passes switches for an MSI' {
        $parameters = InModuleScope Silentwrap -Parameters @{ Info = $msi } {
            ConvertTo-SWGuiRunParameter -InstallerInfo $Info -Form @{ OutputPath = 'C:\Packages'; InstallArguments = '/quiet'; UninstallArguments = '/quiet' }
        }
        $parameters.ContainsKey('InstallArguments') | Should -BeFalse
        $parameters.ContainsKey('UninstallArguments') | Should -BeFalse
    }

    It 'rejects <Text> as the time limit' -ForEach @(
        @{ Text = 'abc' }
        @{ Text = '0' }
        @{ Text = '241' }
    ) {
        $parameters = InModuleScope Silentwrap -Parameters @{ Info = $nsis; Text = $Text } {
            ConvertTo-SWGuiRunParameter -InstallerInfo $Info -Form @{ OutputPath = 'C:\Packages'; InstallArguments = '/S'; UninstallArguments = '/S'; TimeoutMinutes = $Text } -ErrorAction SilentlyContinue
        }
        $parameters | Should -BeNullOrEmpty
    }

    It 'passes an AI suggestion on when its switches were not changed' {
        $suggestion = [pscustomobject]@{ InstallArguments = '-q'; UninstallArguments = '' }
        $parameters = InModuleScope Silentwrap -Parameters @{ Info = $unknown; Suggestion = $suggestion } {
            ConvertTo-SWGuiRunParameter -InstallerInfo $Info -Form @{ OutputPath = 'C:\Packages'; InstallArguments = '-q'; UninstallArguments = '' } -AISuggestion $Suggestion
        }
        $parameters.AISuggestion | Should -Be $suggestion
        $parameters.ContainsKey('InstallArguments') | Should -BeFalse
    }

    It 'treats changed AI switches as the person''s own' {
        $suggestion = [pscustomobject]@{ InstallArguments = '-q'; UninstallArguments = '' }
        $parameters = InModuleScope Silentwrap -Parameters @{ Info = $unknown; Suggestion = $suggestion } {
            ConvertTo-SWGuiRunParameter -InstallerInfo $Info -Form @{ OutputPath = 'C:\Packages'; InstallArguments = '-q -norestart'; UninstallArguments = '' } -AISuggestion $Suggestion
        }
        $parameters.ContainsKey('AISuggestion') | Should -BeFalse
        $parameters.InstallArguments | Should -Be '-q -norestart'
    }

    It 'replaces the failed package when it passes on an AI fix' {
        $fix = [pscustomobject]@{ Purpose = 'Fix'; InstallArguments = '/VERYSILENT'; UninstallArguments = '' }
        $parameters = InModuleScope Silentwrap -Parameters @{ Info = $unknown; Suggestion = $fix } {
            ConvertTo-SWGuiRunParameter -InstallerInfo $Info -Form @{ OutputPath = 'C:\Packages'; InstallArguments = '/VERYSILENT'; UninstallArguments = '' } -AISuggestion $Suggestion
        }
        $parameters.AISuggestion | Should -Be $fix
        $parameters.Force | Should -BeTrue
    }

    It 'turns on the AI fix loop when asked, but not for an MSI' {
        $parameters = InModuleScope Silentwrap -Parameters @{ Info = $nsis } {
            ConvertTo-SWGuiRunParameter -InstallerInfo $Info -Form @{ OutputPath = 'C:\Packages'; InstallArguments = $Info.InstallArguments; UninstallArguments = $Info.UninstallArguments; AIFix = $true }
        }
        $parameters.AIFix | Should -BeTrue
        $parameters = InModuleScope Silentwrap -Parameters @{ Info = $msi } {
            ConvertTo-SWGuiRunParameter -InstallerInfo $Info -Form @{ OutputPath = 'C:\Packages'; AIFix = $true }
        }
        $parameters.ContainsKey('AIFix') | Should -BeFalse
    }

    It 'needs an output folder' {
        $parameters = InModuleScope Silentwrap -Parameters @{ Info = $nsis } {
            ConvertTo-SWGuiRunParameter -InstallerInfo $Info -Form @{ OutputPath = '' } -ErrorAction SilentlyContinue
        }
        $parameters | Should -BeNullOrEmpty
    }
}

Describe 'Get-SWPackageHistory' {
    It 'lists the packages, newest first, with their result' {
        $output = Join-Path $fixtures ('history-' + [guid]::NewGuid().ToString('N'))
        New-SWTestMetadata -Folder (Join-Path $output 'Old_1.0') -Name 'Old' -CreatedAt '2026-01-01T10:00:00Z' -Tests @(@{ FinishedAt = '2026-01-01T10:05:00Z'; Passed = $false })
        New-SWTestMetadata -Folder (Join-Path $output 'New_1.0') -Name 'New' -CreatedAt '2026-02-01T10:00:00Z' -Tests @(@{ FinishedAt = '2026-02-01T10:01:00Z'; Passed = $false }, @{ FinishedAt = '2026-02-01T10:09:00Z'; Passed = $true }) -WithIntuneWin -WithReport
        New-SWTestMetadata -Folder (Join-Path $output 'Untested_1.0') -Name 'Untested' -CreatedAt '2026-01-15T10:00:00Z'
        New-Item -ItemType Directory -Path (Join-Path $output 'NotAPackage') | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $output 'Broken') | Out-Null
        Set-Content -LiteralPath (Join-Path $output 'Broken/silentwrap.json') -Value '{ broken'

        $items = @(InModuleScope Silentwrap -Parameters @{ Output = $output } { Get-SWPackageHistory -OutputPath $Output })

        $items.AppName | Should -Be @('New', 'Untested', 'Old')
        $items[0].Result | Should -Be 'Passed'
        $items[0].TestedAt | Should -Be '2026-02-01T10:09:00Z'
        $items[0].IntuneWinPath | Should -Not -BeNullOrEmpty
        $items[0].ReportPath | Should -Not -BeNullOrEmpty
        $items[1].Result | Should -Be 'Not tested'
        $items[2].Result | Should -Be 'Failed'
        $items[2].IntuneWinPath | Should -Be ''
    }

    It 'returns nothing for a folder that does not exist' {
        $items = @(InModuleScope Silentwrap -Parameters @{ Output = (Join-Path $fixtures 'missing') } { Get-SWPackageHistory -OutputPath $Output })
        $items.Count | Should -Be 0
    }
}

Describe 'Background tasks' {
    It 'passes on status lines, warnings, progress, output and errors' {
        $update = InModuleScope Silentwrap {
            $task = Start-SWBackgroundTask -Script 'param($Parameters) Write-Host "[1/5] Identify  $($Parameters.Name)"; Write-Warning "careful"; Write-Progress -Activity "Testing" -Status "Installing"; Write-Error "soft"; [pscustomobject]@{ Command = (Get-Command -Name Invoke-Silentwrap).Name }' -ArgumentList @(, @{ Name = 'Contoso' })
            $messages = @()
            $progress = $null
            $deadline = (Get-Date).AddSeconds(60)
            do {
                Start-Sleep -Milliseconds 100
                $update = Receive-SWBackgroundTask -Task $task
                $messages += $update.Messages
                if ($update.Progress) {
                    $progress = $update.Progress
                }
            } until ($update.Finished -or (Get-Date) -gt $deadline)
            [pscustomobject]@{ Last = $update; Messages = $messages; Progress = $progress }
        }
        $update.Last.Finished | Should -BeTrue
        $update.Messages.Text | Should -Contain '[1/5] Identify  Contoso'
        $update.Messages.Text | Should -Contain 'WARNING: careful'
        $update.Progress.StatusDescription | Should -Be 'Installing'
        $update.Last.Output[0].Command | Should -Be 'Invoke-Silentwrap'
        $update.Last.Errors | Should -Be @('soft')
    }

    It 'loads the built-in commands as modules, as PSAppDeployToolkit needs' {
        # With snap-ins (Windows PowerShell 5.1's old default) PSAppDeployToolkit
        # fails to import and the Archive module can't find its resources.
        $update = InModuleScope Silentwrap {
            $task = Start-SWBackgroundTask -Script 'Import-Module -Name Microsoft.PowerShell.Archive; $command = Get-Command -Name New-Variable; [pscustomobject]@{ FromModule = $null -ne $command.Module; FromSnapIn = $null -ne $command.PSSnapIn; Archive = (Get-Command -Name Expand-Archive).ModuleName }'
            $deadline = (Get-Date).AddSeconds(60)
            do {
                Start-Sleep -Milliseconds 100
                $update = Receive-SWBackgroundTask -Task $task
            } until ($update.Finished -or (Get-Date) -gt $deadline)
            $update
        }
        $update.Errors | Should -BeNullOrEmpty
        $update.Output[0].FromModule | Should -BeTrue
        $update.Output[0].FromSnapIn | Should -BeFalse
        $update.Output[0].Archive | Should -Be 'Microsoft.PowerShell.Archive'
    }

    It 'reports an error that stops the task' {
        $update = InModuleScope Silentwrap {
            $task = Start-SWBackgroundTask -Script 'throw "boom"'
            $deadline = (Get-Date).AddSeconds(60)
            do {
                Start-Sleep -Milliseconds 100
                $update = Receive-SWBackgroundTask -Task $task
            } until ($update.Finished -or (Get-Date) -gt $deadline)
            $update
        }
        $update.Errors | Should -Be @('boom')
    }

    It 'stops a task and runs its cleanup' {
        $marker = Join-Path $fixtures ('stopped-' + [guid]::NewGuid().ToString('N') + '.txt')
        $update = InModuleScope Silentwrap -Parameters @{ Marker = $marker } {
            $task = Start-SWBackgroundTask -Script 'param($Marker) try { Set-Content -LiteralPath ($Marker + ".started") -Value started; Start-Sleep -Seconds 60 } finally { Set-Content -LiteralPath $Marker -Value done }' -ArgumentList @($Marker)
            # Stop it only once it is inside the try block; importing the module first can take a few seconds.
            $deadline = (Get-Date).AddSeconds(60)
            while (-not (Test-Path -LiteralPath ($Marker + '.started')) -and (Get-Date) -lt $deadline) {
                Start-Sleep -Milliseconds 100
            }
            Stop-SWBackgroundTask -Task $task
            $deadline = (Get-Date).AddSeconds(30)
            do {
                Start-Sleep -Milliseconds 100
                $update = Receive-SWBackgroundTask -Task $task
            } until ($update.Finished -or (Get-Date) -gt $deadline)
            $update
        }
        $update.Finished | Should -BeTrue
        $update.Stopped | Should -BeTrue
        $update.Errors | Should -BeNullOrEmpty
        Test-Path -LiteralPath $marker | Should -BeTrue
    }
}

Describe 'The Silentwrap window' {
    It 'names in the XAML every control the code uses' {
        [xml]$xaml = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../Silentwrap/Gui/MainWindow.xaml') -Raw
        $names = @($xaml.SelectNodes('//*') | ForEach-Object { $_.GetAttribute('Name', 'http://schemas.microsoft.com/winfx/2006/xaml') } | Where-Object { $_ })
        $code = @(
            Get-Content -LiteralPath (Join-Path $PSScriptRoot '../Silentwrap/Public/Show-Silentwrap.ps1') -Raw
            Get-Content -LiteralPath (Join-Path $PSScriptRoot '../Silentwrap/Private/Invoke-SWGuiAction.ps1') -Raw
            Get-Content -LiteralPath (Join-Path $PSScriptRoot '../Silentwrap/Private/Invoke-SWGuiAI.ps1') -Raw
        ) -join "`n"
        $used = @([regex]::Matches($code, '(?:\$c|Controls)\.([A-Z]\w+)') | ForEach-Object { $_.Groups[1].Value }) +
            @([regex]::Matches($code, "'(\w+(?:Box|Button|Combo|Check))'") | ForEach-Object { $_.Groups[1].Value }) | Sort-Object -Unique

        $used.Count | Should -BeGreaterThan 20
        foreach ($name in $used) {
            $names | Should -Contain $name -Because "the code uses the control '$name'"
        }
    }

    It 'loads in WPF with every named control' -Skip:(-not ($IsWindows -or $PSVersionTable.PSEdition -eq 'Desktop')) {
        # WPF needs an STA thread, which Pester's thread may not be.
        $manifest = Join-Path $PSScriptRoot '../Silentwrap/Silentwrap.psd1'
        $runspace = [runspacefactory]::CreateRunspace()
        $runspace.ApartmentState = 'STA'
        $runspace.Open()
        $powershell = [powershell]::Create()
        $powershell.Runspace = $runspace
        [void]$powershell.AddScript({
                param($ModulePath)
                Import-Module -Name $ModulePath
                & (Get-Module -Name Silentwrap) {
                    $loaded = Import-SWGuiWindow
                    [pscustomobject]@{
                        WindowType = $loaded.Window.GetType().FullName
                        Count      = $loaded.Controls.Count
                        Missing    = @($loaded.Controls.Keys | Where-Object { $null -eq $loaded.Controls[$_] })
                    }
                    $loaded.Window.Close()
                }
            }).AddArgument($manifest)
        try {
            $result = $powershell.Invoke()
            $errors = @($powershell.Streams.Error)
        }
        finally {
            $powershell.Dispose()
            $runspace.Dispose()
        }
        $errors | Should -BeNullOrEmpty
        $result[0].WindowType | Should -Be 'System.Windows.Window'
        $result[0].Count | Should -BeGreaterThan 20
        $result[0].Missing | Should -BeNullOrEmpty
    }

    It 'says it needs Windows on other systems' -Skip:($IsWindows -or $PSVersionTable.PSEdition -eq 'Desktop') {
        { Show-Silentwrap -ErrorAction Stop } | Should -Throw '*needs Windows*'
    }
}
