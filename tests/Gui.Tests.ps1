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
            ProductVersion = '1.0'; InstallArguments = $null; UninstallArguments = $null
        }
        $noVersion = [pscustomobject]@{
            Path = 'C:\Installers\vendor-setup.exe'; InstallerType = 'Nsis'; ProductName = 'vendor-setup'; Publisher = $null
            ProductVersion = $null; InstallArguments = '/S'; UninstallArguments = '/S'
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

    It 'asks for the version in plain words when the installer has none' {
        $result = InModuleScope Silentwrap -Parameters @{ Info = $noVersion } {
            $problems = $null
            $parameters = ConvertTo-SWGuiRunParameter -InstallerInfo $Info -Form @{ OutputPath = 'C:\Packages'; AppVersion = ' '; InstallArguments = '/S'; UninstallArguments = '/S' } -ErrorAction SilentlyContinue -ErrorVariable problems
            [pscustomobject]@{ Parameters = $parameters; Problems = @($problems | ForEach-Object { $_.ToString() }) }
        }
        $result.Parameters | Should -BeNullOrEmpty
        $result.Problems[0] | Should -Match 'could not find a version in vendor-setup\.exe'
        $result.Problems[0] | Should -Match 'Version box'
        $result.Problems[0] | Should -Not -Match 'ErrorActionPreference'
    }

    It 'passes the version typed for an installer that has none' {
        $parameters = InModuleScope Silentwrap -Parameters @{ Info = $noVersion } {
            ConvertTo-SWGuiRunParameter -InstallerInfo $Info -Form @{ OutputPath = 'C:\Packages'; AppVersion = '3.0.24'; InstallArguments = '/S'; UninstallArguments = '/S' }
        }
        $parameters.AppVersion | Should -Be '3.0.24'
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
            Get-Content -LiteralPath (Join-Path $PSScriptRoot '../Silentwrap/Private/Invoke-SWGuiCatalog.ps1') -Raw
            Get-Content -LiteralPath (Join-Path $PSScriptRoot '../Silentwrap/Private/Invoke-SWGuiHome.ps1') -Raw
        ) -join "`n"
        $used = @([regex]::Matches($code, '(?:\$c|Controls)\.([A-Z]\w+)') | ForEach-Object { $_.Groups[1].Value }) +
            @([regex]::Matches($code, "'(\w+(?:Box|Button|Combo|Check))'") | ForEach-Object { $_.Groups[1].Value }) | Sort-Object -Unique
        # CatalogCheck is a kind of task, not a control.
        $used = @($used | Where-Object { $_ -ne 'CatalogCheck' })

        $used.Count | Should -BeGreaterThan 20
        foreach ($name in $used) {
            $names | Should -Contain $name -Because "the code uses the control '$name'"
        }
    }

    It 'names in the Add to Intune XAML every control its code uses' {
        [xml]$xaml = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../Silentwrap/Gui/IntuneWindow.xaml') -Raw
        $names = @($xaml.SelectNodes('//*') | ForEach-Object { $_.GetAttribute('Name', 'http://schemas.microsoft.com/winfx/2006/xaml') } | Where-Object { $_ })
        $code = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../Silentwrap/Private/Show-SWGuiIntuneWindow.ps1') -Raw
        $used = @([regex]::Matches($code, '(?:\$c|Controls)\.(Intune\w+)') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)

        $used.Count | Should -BeGreaterThan 5
        foreach ($name in $used) {
            $names | Should -Contain $name -Because "the code uses the control '$name'"
        }
    }

    It 'loads <File> in WPF with every named control' -Skip:(-not ($IsWindows -or $PSVersionTable.PSEdition -eq 'Desktop')) -ForEach @(
        @{ File = 'MainWindow.xaml'; Controls = 80 }
        @{ File = 'IntuneWindow.xaml'; Controls = 7 }
    ) {
        # WPF needs an STA thread, which Pester's thread may not be.
        $manifest = Join-Path $PSScriptRoot '../Silentwrap/Silentwrap.psd1'
        $runspace = [runspacefactory]::CreateRunspace()
        $runspace.ApartmentState = 'STA'
        $runspace.Open()
        $powershell = [powershell]::Create()
        $powershell.Runspace = $runspace
        [void]$powershell.AddScript({
                param($ModulePath, $File)
                Import-Module -Name $ModulePath
                & (Get-Module -Name Silentwrap) {
                    param($File)
                    $loaded = Import-SWGuiWindow -XamlPath (Join-Path -Path $script:SWModuleRoot -ChildPath ('Gui/' + $File))
                    [pscustomobject]@{
                        WindowType = $loaded.Window.GetType().FullName
                        Count      = $loaded.Controls.Count
                        Missing    = @($loaded.Controls.Keys | Where-Object { $null -eq $loaded.Controls[$_] })
                    }
                    $loaded.Window.Close()
                } $File
            }).AddArgument($manifest).AddArgument($File)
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
        $result[0].Count | Should -BeGreaterOrEqual $Controls
        $result[0].Missing | Should -BeNullOrEmpty
    }

    It 'says it needs Windows on other systems' -Skip:($IsWindows -or $PSVersionTable.PSEdition -eq 'Desktop') {
        { Show-Silentwrap -ErrorAction Stop } | Should -Throw '*needs Windows*'
    }
}

Describe 'ConvertTo-SWFriendlyError' {
    It 'removes the -ErrorAction Stop wrapper from <Kind>' -ForEach @(
        @{ Kind = 'a text' }
        @{ Kind = 'an exception' }
    ) {
        $text = InModuleScope Silentwrap -Parameters @{ Kind = $Kind } {
            $wrapped = 'The running command stopped because the preference variable "ErrorActionPreference" or common parameter is set to Stop: No version was found.'
            if ($Kind -eq 'a text') {
                ConvertTo-SWFriendlyError -Text $wrapped
            }
            else {
                ConvertTo-SWFriendlyError -Exception ([System.Exception]::new($wrapped))
            }
        }
        $text | Should -BeExactly 'No version was found.'
    }

    It 'reads the original message of a stopped command' {
        $text = InModuleScope Silentwrap {
            try {
                Write-Error -Message 'No version was found in ''vlc.exe''.' -ErrorAction Stop
            }
            catch {
                $record = $_
            }
            ConvertTo-SWFriendlyError -Exception ([System.Management.Automation.ActionPreferenceStopException]::new($record))
        }
        $text | Should -BeExactly 'No version was found in ''vlc.exe''.'
    }
}

Describe 'ConvertTo-SWSetupSummary' {
    BeforeAll {
        function New-SWTestCheck([hashtable]$Change = @{}) {
            $status = [ordered]@{ 'PowerShell' = 'Pass'; 'Windows edition' = 'Pass'; 'Virtualization' = 'Pass'; 'Windows Sandbox' = 'Pass'; 'Running Sandbox' = 'Pass'; 'Execution policy' = 'Warning'; 'Network: GitHub' = 'Pass' }
            foreach ($name in $Change.Keys) {
                $status[$name] = $Change[$name]
            }
            foreach ($name in $status.Keys) {
                [pscustomobject]@{ Check = $name; Status = $status[$name]; Detail = "$name detail."; Fix = "$name fix." }
            }
        }
    }

    It 'says <State> when <Case>' -ForEach @(
        @{ Case = 'everything passes'; Change = @{}; State = 'Ready'; Title = '*is ready'; Button = $false }
        @{ Case = 'the edition has no Sandbox'; Change = @{ 'Windows edition' = 'Fail'; 'Windows Sandbox' = 'Fail' }; State = 'Blocked'; Title = '*cannot run the test'; Button = $false }
        @{ Case = 'virtualization is off'; Change = @{ 'Virtualization' = 'Fail'; 'Windows Sandbox' = 'Fail' }; State = 'Action'; Title = '*virtualization'; Button = $false }
        @{ Case = 'the Sandbox feature is off'; Change = @{ 'Windows Sandbox' = 'Fail' }; State = 'Action'; Title = '*turn on Windows Sandbox'; Button = $true }
        @{ Case = 'a Sandbox is open'; Change = @{ 'Running Sandbox' = 'Warning' }; State = 'Action'; Title = 'Close Windows Sandbox*'; Button = $false }
        @{ Case = 'a download site is blocked'; Change = @{ 'Network: GitHub' = 'Warning' }; State = 'Action'; Title = '*cannot reach GitHub'; Button = $false }
    ) {
        $checks = @(New-SWTestCheck $Change)
        $summary = InModuleScope Silentwrap -Parameters @{ Checks = $checks } { ConvertTo-SWSetupSummary -Check $Checks }
        $summary.State | Should -Be $State
        $summary.Title | Should -BeLike $Title
        $summary.CanTurnOnSandbox | Should -Be $Button
    }

    It 'does not call this PC ready when the checks gave nothing' {
        $summary = InModuleScope Silentwrap { ConvertTo-SWSetupSummary -Check @() }
        $summary.State | Should -Be 'Unknown'
    }
}

Describe 'ConvertTo-SWIntuneField' {
    It 'lists a registry version rule with the field names of the Intune form' {
        $app = '{ "displayName": "Contoso", "displayVersion": "2.0", "publisher": "", "installCommandLine": "i.exe", "uninstallCommandLine": "u.exe", "rules": [ { "@odata.type": "#microsoft.graph.win32LobAppRegistryRule", "check32BitOn64System": true, "keyPath": "HKLM\\Contoso", "valueName": "DisplayVersion", "operationType": "version", "comparisonValue": "2.0" } ] }' | ConvertFrom-Json
        $fields = @(InModuleScope Silentwrap -Parameters @{ App = $app } { ConvertTo-SWIntuneField -IntuneApp $App })
        $value = @{}
        $fields | ForEach-Object { $value[$_.Label] = $_.Value }
        $value['Name'] | Should -Be 'Contoso'
        $value['Rule type'] | Should -Be 'Registry'
        $value['Key path'] | Should -Be 'HKLM\Contoso'
        $value['Detection method'] | Should -Be 'Version comparison'
        $value['Value'] | Should -Be '2.0'
        $value['Associated with a 32-bit app on 64-bit clients'] | Should -Be 'Yes'
        $fields.Label | Should -Not -Contain 'Publisher' -Because 'an empty value has nothing to copy'
    }

    It 'lists an MSI rule by its product code' {
        $app = '{ "displayName": "Contoso", "rules": [ { "@odata.type": "#microsoft.graph.win32LobAppProductCodeRule", "productCode": "{ABC}" } ] }' | ConvertFrom-Json
        $fields = @(InModuleScope Silentwrap -Parameters @{ App = $app } { ConvertTo-SWIntuneField -IntuneApp $App })
        ($fields | Where-Object { $_.Label -eq 'Rule type' }).Value | Should -Be 'MSI'
        ($fields | Where-Object { $_.Label -eq 'MSI product code' }).Value | Should -Be '{ABC}'
        $fields.Label | Should -Not -Contain 'Key path'
    }
}

Describe 'Get-SWGuiExistingPackage' {
    It 'finds the package this run would replace, and only a Silentwrap package' {
        $output = Join-Path $fixtures ('existing-' + [guid]::NewGuid().ToString('N'))
        $info = [pscustomobject]@{ ProductName = 'Contoso Editor'; ProductVersion = '1.0' }
        New-Item -ItemType Directory -Path (Join-Path $output 'Contoso_Editor_1.0') -Force | Out-Null
        InModuleScope Silentwrap -Parameters @{ Info = $info; Output = $output } { Get-SWGuiExistingPackage -InstallerInfo $Info -Parameters @{ OutputPath = $Output } } | Should -BeNullOrEmpty

        Set-Content -LiteralPath (Join-Path $output 'Contoso_Editor_1.0/silentwrap.json') -Value '{}'
        InModuleScope Silentwrap -Parameters @{ Info = $info; Output = $output } { Get-SWGuiExistingPackage -InstallerInfo $Info -Parameters @{ OutputPath = $Output } } | Should -Be (Join-Path $output 'Contoso_Editor_1.0')
        InModuleScope Silentwrap -Parameters @{ Info = $info; Output = $output } { Get-SWGuiExistingPackage -InstallerInfo $Info -Parameters @{ OutputPath = $Output; AppVersion = '2.0' } } | Should -BeNullOrEmpty
    }
}
