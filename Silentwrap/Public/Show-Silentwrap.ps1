function Show-Silentwrap {
    <#
    .SYNOPSIS
    Opens the Silentwrap window, to package and test an installer without typing commands.

    .DESCRIPTION
    Opens a window that does everything Invoke-Silentwrap does:

    1. Choose an installer (or drop it on the window) and an output folder,
       then click Identify.
    2. Review what Silentwrap found: the installer type, the evidence, the
       app name, publisher and version, and the silent switches. Change
       them if the vendor documents other switches. An installer Silentwrap
       does not recognise needs the switches from the vendor's documentation.
    3. Click Package and test. The test runs in Windows Sandbox while the
       window shows each step and the log.
    4. See whether it passed, and open the package folder, the report, or
       copy the Intune settings.

    The History tab lists the packages already in the output folder.

    The window calls the same commands as Invoke-Silentwrap, in a background
    runspace so it stays responsive. It remembers the output folder and test
    options in settings.json in %LOCALAPPDATA%\Silentwrap.

    The command returns when the window is closed. Closing it during a run
    stops the run and closes Windows Sandbox.

    .PARAMETER Path
    An installer to identify as soon as the window opens.

    .PARAMETER OutputPath
    The output folder to start with, instead of the one used last time.

    .EXAMPLE
    Show-Silentwrap

    Opens the window.

    .EXAMPLE
    Show-Silentwrap -Path C:\Installers\npp.8.9.9.1.Installer.x64.exe -OutputPath C:\Packages

    Opens the window and identifies the Notepad++ installer straight away.
    #>
    [CmdletBinding()]
    param(
        [string]$Path,

        [string]$OutputPath
    )

    if (-not (Test-SWIsWindows)) {
        Write-Error -Message 'The Silentwrap window needs Windows. On other systems, use Get-SWInstallerInfo and New-SWPackage.' -Category NotImplemented
        return
    }

    # WPF needs a single-threaded apartment. Windows PowerShell 5.1 has one;
    # where the thread is not STA, run the window in a runspace of its own.
    if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne [System.Threading.ApartmentState]::STA) {
        $runspace = [runspacefactory]::CreateRunspace($Host)
        $runspace.ApartmentState = [System.Threading.ApartmentState]::STA
        $runspace.ThreadOptions = [System.Management.Automation.Runspaces.PSThreadOptions]::ReuseThread
        $runspace.Open()
        $powershell = [powershell]::Create()
        $powershell.Runspace = $runspace
        $parameters = @{}
        foreach ($name in $PSBoundParameters.Keys) {
            $parameters[$name] = $PSBoundParameters[$name]
        }
        $manifest = Join-Path -Path $script:SWModuleRoot -ChildPath 'Silentwrap.psd1'
        [void]$powershell.AddScript('param($ModulePath, $Parameters) Import-Module -Name $ModulePath; Show-Silentwrap @Parameters').AddArgument($manifest).AddArgument($parameters)
        try {
            [void]$powershell.Invoke()
            foreach ($problem in $powershell.Streams.Error) {
                Write-Error -ErrorRecord $problem
            }
        }
        finally {
            $powershell.Dispose()
            $runspace.Dispose()
        }
        return
    }

    Add-Type -AssemblyName System.Windows.Forms
    $loaded = Import-SWGuiWindow
    $timer = New-Object -TypeName System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(250)
    $gui = @{
        Window   = $loaded.Window
        Controls = $loaded.Controls
        Timer    = $timer
        State    = @{
            Info           = $null
            Task           = $null
            TaskKind       = $null
            Result         = $null
            Settings       = Get-SWSetting
            AI             = $null
            AISuggestion   = $null
            LoadingAI      = $false
            AIFixAvailable = $false
        }
    }
    $c = $gui.Controls
    $settings = $gui.State.Settings

    # Starting values: the parameters, then the saved settings, then defaults.
    $c.TaglineText.Text = ('Version {0}. Turn an installer into an Intune package whose silent install and uninstall are proven in Windows Sandbox.' -f $MyInvocation.MyCommand.Module.Version)
    $startFolder = $settings.OutputPath
    if ($OutputPath) {
        $startFolder = $OutputPath
    }
    if (-not $startFolder) {
        $startFolder = Join-Path -Path ([System.Environment]::GetFolderPath('MyDocuments')) -ChildPath 'Silentwrap Packages'
    }
    $c.OutputPathBox.Text = $startFolder
    $c.TestHostCombo.SelectedIndex = 0
    if ($settings.TestHost -eq 'Local') {
        $c.TestHostCombo.SelectedIndex = 1
    }
    $c.TimeoutBox.Text = [string]$settings.TimeoutMinutes
    $c.AllowNetworkCheck.IsChecked = [bool]$settings.AllowNetwork
    $c.AIAutoFixCheck.IsChecked = [bool]$settings.AIAutoFix
    if ($Path) {
        $c.InstallerPathBox.Text = $Path
    }
    $c.CancelButton.IsEnabled = $false
    Show-SWGuiAISetting -Gui $gui
    Clear-SWGuiReview -Gui $gui

    # Event handlers. They run while ShowDialog (below) runs, so they see $gui.
    # A handler's event arguments are $args[1].
    $timer.Add_Tick({
            Invoke-SWGuiAction -Gui $gui -Action { Receive-SWGuiTask -Gui $gui }
        })

    $c.BrowseInstallerButton.Add_Click({
            Invoke-SWGuiAction -Gui $gui -Action {
                $dialog = New-Object -TypeName Microsoft.Win32.OpenFileDialog
                $dialog.Title = 'Choose an installer'
                $dialog.Filter = 'Installers (*.msi;*.exe)|*.msi;*.exe|All files (*.*)|*.*'
                if ($dialog.ShowDialog($gui.Window)) {
                    $gui.Controls.InstallerPathBox.Text = $dialog.FileName
                    Invoke-SWGuiIdentify -Gui $gui
                }
            }
        })

    $c.BrowseOutputButton.Add_Click({
            Invoke-SWGuiAction -Gui $gui -Action {
                $dialog = New-Object -TypeName System.Windows.Forms.FolderBrowserDialog
                $dialog.Description = 'Choose the folder where Silentwrap creates the package folders.'
                $dialog.ShowNewFolderButton = $true
                $current = $gui.Controls.OutputPathBox.Text.Trim()
                if ($current -and (Test-Path -LiteralPath $current -PathType Container)) {
                    $dialog.SelectedPath = $current
                }
                if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
                    $gui.Controls.OutputPathBox.Text = $dialog.SelectedPath
                    Show-SWGuiHistory -Gui $gui
                }
                $dialog.Dispose()
            }
        })

    $c.InstallerPathBox.Add_TextChanged({
            # Another installer: what was identified no longer applies.
            $info = $gui.State.Info
            if ($null -ne $info -and $gui.Controls.InstallerPathBox.Text.Trim().Trim('"') -ne $info.Path) {
                Clear-SWGuiReview -Gui $gui
            }
        })

    $c.IdentifyButton.Add_Click({
            Invoke-SWGuiAction -Gui $gui -Action { Invoke-SWGuiIdentify -Gui $gui }
        })

    $c.DocumentationLink.Add_RequestNavigate({
            $linkEvent = $args[1]
            Invoke-SWGuiAction -Gui $gui -Action {
                if ($linkEvent.Uri.Scheme -eq 'https') {
                    Start-Process -FilePath $linkEvent.Uri.AbsoluteUri
                }
                $linkEvent.Handled = $true
            }
        })

    $c.AskAIButton.Add_Click({
            Invoke-SWGuiAction -Gui $gui -Action { Invoke-SWGuiAskAI -Gui $gui }
        })
    $c.AIFixButton.Add_Click({
            Invoke-SWGuiAction -Gui $gui -Action { Invoke-SWGuiAIFix -Gui $gui }
        })

    $c.AIProviderCombo.Add_SelectionChanged({
            if (-not $gui.State.LoadingAI) {
                Invoke-SWGuiAction -Gui $gui -Action { Update-SWGuiAIForm -Gui $gui }
            }
        })
    $c.AISaveButton.Add_Click({
            Invoke-SWGuiAction -Gui $gui -Action { Save-SWGuiAISetting -Gui $gui }
        })
    $c.AITestButton.Add_Click({
            Invoke-SWGuiAction -Gui $gui -Action {
                if ($gui.State.Task) {
                    return
                }
                Save-SWGuiAISetting -Gui $gui
                if (-not $gui.State.AI.Enabled) {
                    return
                }
                $gui.Controls.AIStatusText.Text = ('Testing the connection to {0}...' -f $gui.State.AI.ProviderName)
                $gui.State.TaskKind = 'AITest'
                $gui.State.Task = Start-SWBackgroundTask -Script 'Get-SWAIConfiguration -TestConnection'
                Set-SWGuiBusy -Gui $gui -Busy $true
                $gui.Timer.Start()
            }
        })
    $c.AIRemoveKeyButton.Add_Click({
            Invoke-SWGuiAction -Gui $gui -Action {
                $provider = [string]$gui.Controls.AIProviderCombo.SelectedItem.Tag
                if ($provider -eq 'None') {
                    return
                }
                if (Show-SWGuiMessage -Gui $gui -YesNo -Icon Question -Message 'Delete the saved key for this provider?') {
                    $settings = Get-SWSetting
                    $parameters = @{ Provider = $provider; RemoveKey = $true; WebSearch = [bool]$settings.AIWebSearch; ErrorAction = 'Stop' }
                    if ($settings.AIProvider -eq $provider) {
                        $parameters.Model = $settings.AIModel
                        $parameters.Endpoint = $settings.AIEndpoint
                    }
                    try {
                        Set-SWAIConfiguration @parameters | Out-Null
                        $gui.Controls.AIStatusText.Text = 'The saved key was deleted.'
                    }
                    catch {
                        # Azure OpenAI without an endpoint can't be saved, but the key file is gone.
                        $gui.Controls.AIStatusText.Text = 'The saved key was deleted.'
                    }
                    Show-SWGuiAISetting -Gui $gui
                }
            }
        })

    $c.RunButton.Add_Click({
            Invoke-SWGuiAction -Gui $gui -Action { Invoke-SWGuiRun -Gui $gui }
        })

    $c.CancelButton.Add_Click({
            Invoke-SWGuiAction -Gui $gui -Action {
                if ($gui.State.Task) {
                    Stop-SWBackgroundTask -Task $gui.State.Task
                    $gui.Controls.CancelButton.IsEnabled = $false
                    $gui.Controls.ProgressText.Text = 'Stopping, and closing Windows Sandbox.'
                }
            }
        })

    $c.OpenFolderButton.Add_Click({
            Invoke-SWGuiAction -Gui $gui -Action { Open-SWGuiPath -Path $gui.State.Result.PackageRoot }
        })
    $c.OpenReportButton.Add_Click({
            Invoke-SWGuiAction -Gui $gui -Action { Open-SWGuiPath -Path $gui.State.Result.ReportPath }
        })
    $c.CopyIntuneButton.Add_Click({
            Invoke-SWGuiAction -Gui $gui -Action {
                $json = Get-Content -LiteralPath $gui.State.Result.IntuneJsonPath -Raw
                [System.Windows.Clipboard]::SetText($json)
                $gui.Controls.FooterText.Text = 'The Intune settings (intune.json) are on the clipboard.'
            }
        })

    $c.RefreshHistoryButton.Add_Click({
            Invoke-SWGuiAction -Gui $gui -Action { Show-SWGuiHistory -Gui $gui }
        })
    $c.MainTabs.Add_SelectionChanged({
            $tabEvent = $args[1]
            if ($tabEvent.OriginalSource -eq $gui.Controls.MainTabs -and $gui.Controls.MainTabs.SelectedItem -eq $gui.Controls.HistoryTab) {
                Invoke-SWGuiAction -Gui $gui -Action { Show-SWGuiHistory -Gui $gui }
            }
        })
    $c.HistoryOpenFolderButton.Add_Click({
            Invoke-SWGuiAction -Gui $gui -Action {
                $item = $gui.Controls.HistoryGrid.SelectedItem
                if ($item) {
                    Open-SWGuiPath -Path $item.PackageRoot
                }
            }
        })
    $c.HistoryOpenReportButton.Add_Click({
            Invoke-SWGuiAction -Gui $gui -Action {
                $item = $gui.Controls.HistoryGrid.SelectedItem
                if ($item -and $item.ReportPath) {
                    Open-SWGuiPath -Path $item.ReportPath
                }
                elseif ($item) {
                    Show-SWGuiMessage -Gui $gui -Message 'This package has no report yet.'
                }
            }
        })

    # Drop an installer anywhere on the window. Preview events, because text
    # boxes handle drag and drop themselves.
    $gui.Window.Add_PreviewDragOver({
            $dragEvent = $args[1]
            $dragEvent.Effects = [System.Windows.DragDropEffects]::None
            if ($dragEvent.Data.GetDataPresent([System.Windows.DataFormats]::FileDrop) -and -not $gui.State.Task) {
                $dragEvent.Effects = [System.Windows.DragDropEffects]::Copy
            }
            $dragEvent.Handled = $true
        })
    $gui.Window.Add_PreviewDrop({
            $dropEvent = $args[1]
            Invoke-SWGuiAction -Gui $gui -Action {
                $dropEvent.Handled = $true
                if ($gui.State.Task -or -not $dropEvent.Data.GetDataPresent([System.Windows.DataFormats]::FileDrop)) {
                    return
                }
                $files = @($dropEvent.Data.GetData([System.Windows.DataFormats]::FileDrop))
                if ($files.Count -gt 0) {
                    $gui.Controls.MainTabs.SelectedItem = $gui.Controls.PackageTab
                    $gui.Controls.InstallerPathBox.Text = [string]$files[0]
                    Invoke-SWGuiIdentify -Gui $gui
                }
            }
        })

    $gui.Window.Add_Loaded({
            if ($gui.Controls.InstallerPathBox.Text) {
                Invoke-SWGuiAction -Gui $gui -Action { Invoke-SWGuiIdentify -Gui $gui }
            }
        })

    $gui.Window.Add_Closing({
            $closeEvent = $args[1]
            $task = $gui.State.Task
            if ($null -eq $task -or $task.Finished) {
                return
            }
            if ($gui.State.TaskKind -eq 'Run') {
                $stop = Show-SWGuiMessage -Gui $gui -YesNo -Icon Question -Message 'A test is running. Stop it and close Windows Sandbox?'
                if (-not $stop) {
                    $closeEvent.Cancel = $true
                    return
                }
            }
            $gui.Timer.Stop()
            # Stop and wait, so Windows Sandbox is closed before the window is gone.
            $task.Stopped = $true
            try {
                $runspace = $task.PowerShell.Runspace
                $task.PowerShell.Stop()
                $task.PowerShell.Dispose()
                $runspace.Dispose()
            }
            catch {
                Write-Verbose "Stopping the background task: $($_.Exception.Message)"
            }
            $gui.State.Task = $null
        })

    [void]$gui.Window.ShowDialog()
    $timer.Stop()
}
