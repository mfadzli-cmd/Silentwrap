# The logic behind the Silentwrap window (Show-Silentwrap).
#
# Each function takes the $Gui hashtable that Show-Silentwrap builds:
#   Window    the WPF window
#   Controls  the named elements, by name
#   State     what the window is doing: Info (the identified installer),
#             Task (a background task), TaskKind, Result, Settings
#   Timer     the DispatcherTimer that reads the background task
#
# The window never runs Silentwrap commands itself. Identify and Run start a
# background task (Start-SWBackgroundTask), so the window stays responsive,
# and the timer passes what the task writes to the window.

function Invoke-SWGuiAction {
    <#
    .SYNOPSIS
    Runs an event handler of the Silentwrap window and shows any error in a message box.

    .DESCRIPTION
    An error that escapes a WPF event handler closes the window, so every
    handler runs through this.

    .PARAMETER Gui
    The window state from Show-Silentwrap.

    .PARAMETER Action
    The handler.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Gui,

        [Parameter(Mandatory)]
        [scriptblock]$Action
    )

    try {
        & $Action
    }
    catch {
        Show-SWGuiMessage -Gui $Gui -Message $_.Exception.Message -Icon Error
    }
}

function Show-SWGuiMessage {
    <#
    .SYNOPSIS
    Shows a message box over the Silentwrap window.

    .PARAMETER Gui
    The window state from Show-Silentwrap.

    .PARAMETER Message
    The text.

    .PARAMETER Icon
    Information, Warning, Error or Question.

    .PARAMETER YesNo
    Shows Yes and No, and returns $true for Yes.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Gui,

        [Parameter(Mandatory)]
        [string]$Message,

        [ValidateSet('Information', 'Warning', 'Error', 'Question')]
        [string]$Icon = 'Information',

        [switch]$YesNo
    )

    $buttons = [System.Windows.MessageBoxButton]::OK
    if ($YesNo) {
        $buttons = [System.Windows.MessageBoxButton]::YesNo
    }
    $answer = [System.Windows.MessageBox]::Show($Gui.Window, $Message, 'Silentwrap', $buttons, [System.Windows.MessageBoxImage]$Icon)
    if ($YesNo) {
        return ($answer -eq [System.Windows.MessageBoxResult]::Yes)
    }
}

function Open-SWGuiPath {
    <#
    .SYNOPSIS
    Opens a folder in File Explorer, or a file in its default app.

    .DESCRIPTION
    A Markdown report opens in Notepad when no app is set up for .md files.

    .PARAMETER Path
    The file or folder.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "'$Path' does not exist any more."
    }
    if (Test-Path -LiteralPath $Path -PathType Container) {
        Start-Process -FilePath 'explorer.exe' -ArgumentList ('"{0}"' -f $Path)
        return
    }
    try {
        Start-Process -FilePath $Path -ErrorAction Stop
    }
    catch {
        Start-Process -FilePath 'notepad.exe' -ArgumentList ('"{0}"' -f $Path)
    }
}

function Set-SWGuiBusy {
    <#
    .SYNOPSIS
    Turns the window's controls off while a background task runs, and on again after.

    .PARAMETER Gui
    The window state from Show-Silentwrap.

    .PARAMETER Busy
    $true while a task runs.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Gui,

        [Parameter(Mandatory)]
        [bool]$Busy
    )

    if (-not $PSCmdlet.ShouldProcess('Silentwrap window', 'Set busy')) {
        return
    }
    $c = $Gui.Controls
    $hasInfo = $null -ne $Gui.State.Info
    foreach ($name in @('InstallerPathBox', 'OutputPathBox', 'BrowseInstallerButton', 'BrowseOutputButton', 'IdentifyButton')) {
        $c[$name].IsEnabled = -not $Busy
    }
    $c.ReviewGroup.IsEnabled = $hasInfo -and -not $Busy
    $c.RunGroup.IsEnabled = $hasInfo -or ($Busy -and $Gui.State.TaskKind -eq 'Run')
    $c.RunButton.IsEnabled = $hasInfo -and -not $Busy
    foreach ($name in @('TestHostCombo', 'TimeoutBox', 'AllowNetworkCheck', 'ForceCheck', 'AIAutoFixCheck')) {
        $c[$name].IsEnabled = -not $Busy
    }
    $c.AIFixButton.IsEnabled = -not $Busy -and $Gui.State.AIFixAvailable
    $c.CancelButton.IsEnabled = $Busy -and $Gui.State.TaskKind -eq 'Run'
}

function Clear-SWGuiReview {
    <#
    .SYNOPSIS
    Forgets the identified installer, for example when another installer is chosen.

    .PARAMETER Gui
    The window state from Show-Silentwrap.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Gui
    )

    $c = $Gui.Controls
    $Gui.State.Info = $null
    $c.DetectionBanner.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString('#FFEFF3FB')
    $c.DetectionText.Text = 'Identify an installer to see what Silentwrap found.'
    $c.DetectionDetailText.Text = ''
    $c.DocumentationText.Visibility = 'Collapsed'
    foreach ($name in @('AppNameBox', 'AppVendorBox', 'AppVersionBox', 'InstallArgumentsBox', 'UninstallArgumentsBox', 'EvidenceBox')) {
        $c[$name].Text = ''
    }
    $c.ReviewGroup.IsEnabled = $false
    $c.RunGroup.IsEnabled = $false
    $c.IdentifyStatusText.Text = ''
    $Gui.State.AISuggestion = $null
    $c.AISuggestionBanner.Visibility = 'Collapsed'
    $Gui.State.AIFixAvailable = $false
    $c.AIFixPanel.Visibility = 'Collapsed'
    Update-SWGuiAIPanel -Gui $Gui
}

function Invoke-SWGuiIdentify {
    <#
    .SYNOPSIS
    Starts identifying the chosen installer in the background.

    .PARAMETER Gui
    The window state from Show-Silentwrap.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Gui
    )

    $c = $Gui.Controls
    $path = $c.InstallerPathBox.Text.Trim().Trim('"')
    if (-not $path) {
        Show-SWGuiMessage -Gui $Gui -Message 'Choose an installer first: an .msi or .exe file.' -Icon Warning
        return
    }
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        Show-SWGuiMessage -Gui $Gui -Message "There is no file at '$path'." -Icon Warning
        return
    }
    if ([System.IO.Path]::GetExtension($path) -notin @('.msi', '.exe')) {
        Show-SWGuiMessage -Gui $Gui -Message 'Silentwrap packages .msi and .exe installers.' -Icon Warning
        return
    }
    $c.InstallerPathBox.Text = $path

    Clear-SWGuiReview -Gui $Gui
    $c.ResultGroup.Visibility = 'Collapsed'
    $c.IdentifyStatusText.Text = 'Reading the installer...'
    $c.FooterText.Text = "Identifying $([System.IO.Path]::GetFileName($path))."
    $Gui.State.TaskKind = 'Identify'
    $Gui.State.Task = Start-SWBackgroundTask -Script 'param($Path) Get-SWInstallerInfo -Path $Path' -ArgumentList @($path)
    Set-SWGuiBusy -Gui $Gui -Busy $true
    $Gui.Timer.Start()
}

function Show-SWGuiInstallerInfo {
    <#
    .SYNOPSIS
    Fills the Review section with what Get-SWInstallerInfo found.

    .PARAMETER Gui
    The window state from Show-Silentwrap.

    .PARAMETER Info
    The result of Get-SWInstallerInfo.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Gui,

        [Parameter(Mandatory)]
        [object]$Info
    )

    $c = $Gui.Controls
    $brush = [System.Windows.Media.BrushConverter]::new()
    # Set the path before State.Info, so the TextChanged handler keeps the result.
    $c.InstallerPathBox.Text = [string]$Info.Path
    $Gui.State.Info = $Info
    $type = [string]$Info.InstallerType

    $facts = @()
    foreach ($pair in @(@('Product', $Info.ProductName), @('Version', $Info.ProductVersion), @('Publisher', $Info.Publisher), @('Size', ('{0:N1} MB' -f ($Info.FileSize / 1MB))))) {
        if ($pair[1]) {
            $facts += ('{0}: {1}' -f $pair[0], $pair[1])
        }
    }
    $c.DetectionDetailText.Text = $facts -join '    '

    if ($type -eq 'Unknown') {
        $c.DetectionBanner.Background = $brush.ConvertFromString('#FFFFF4DC')
        $c.DetectionText.Text = 'Not recognised. Silentwrap does not guess silent switches, so enter the ones from the vendor''s documentation. The test proves them.'
        $c.IdentifyStatusText.Text = 'Not recognised.'
    }
    else {
        $c.DetectionBanner.Background = $brush.ConvertFromString('#FFE7F6EC')
        $c.DetectionText.Text = ('{0} installer, {1} confidence.' -f $Info.InstallerTypeName, $Info.Confidence)
        $c.IdentifyStatusText.Text = ('{0}, {1} confidence.' -f $type, $Info.Confidence)
    }

    $documentation = [string](Get-SWPropertyValue $Info 'Documentation')
    if ($documentation -match '^https://') {
        $c.DocumentationRun.Text = 'Documented switches: ' + $documentation
        $c.DocumentationLink.NavigateUri = [uri]$documentation
        $c.DocumentationText.Visibility = 'Visible'
    }
    else {
        $c.DocumentationText.Visibility = 'Collapsed'
    }

    $c.AppNameBox.Text = [string]$Info.ProductName
    $c.AppVendorBox.Text = [string]$Info.Publisher
    $c.AppVersionBox.Text = [string]$Info.ProductVersion
    $c.InstallArgumentsBox.Text = [string]$Info.InstallArguments
    $c.UninstallArgumentsBox.Text = [string]$Info.UninstallArguments
    $isMsi = $type -eq 'Msi'
    $c.InstallArgumentsBox.IsEnabled = -not $isMsi
    $c.UninstallArgumentsBox.IsEnabled = -not $isMsi
    if ($isMsi) {
        $c.SwitchesHintText.Text = 'An MSI always uses the standard Windows Installer switches.'
    }
    elseif ($type -eq 'Unknown') {
        $c.SwitchesHintText.Text = 'Required: the silent install switches. Leave the uninstall switches empty if the uninstaller needs none.'
    }
    else {
        $c.SwitchesHintText.Text = 'Change these only if the vendor documents other switches. The test proves whatever is used.'
    }

    $lines = New-Object -TypeName System.Collections.Generic.List[string]
    $lines.Add(('File: {0}' -f $Info.FileName))
    $lines.Add(('SHA-256: {0}' -f $Info.Sha256))
    foreach ($item in @($Info.Evidence | Where-Object { $_ })) {
        $lines.Add(('Marker: {0} ({1}, {2} confidence) at offset {3}. {4}' -f $item.Marker, $item.InstallerType, $item.Confidence, $item.Offset, $item.Detail))
    }
    foreach ($note in @($Info.Notes | Where-Object { $_ })) {
        $lines.Add('Note: ' + $note)
    }
    foreach ($warning in @($Info.Warnings | Where-Object { $_ })) {
        $lines.Add('Warning: ' + $warning)
    }
    $c.EvidenceBox.Text = $lines -join [Environment]::NewLine
    $c.FooterText.Text = 'Review the details, then package and test.'
    Update-SWGuiAIPanel -Gui $Gui
}

function Invoke-SWGuiRun {
    <#
    .SYNOPSIS
    Starts Invoke-Silentwrap in the background with the values in the window.

    .PARAMETER Gui
    The window state from Show-Silentwrap.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Gui
    )

    $c = $Gui.Controls
    $info = $Gui.State.Info
    if ($null -eq $info) {
        return
    }
    $form = @{
        OutputPath         = $c.OutputPathBox.Text
        AppName            = $c.AppNameBox.Text
        AppVendor          = $c.AppVendorBox.Text
        AppVersion         = $c.AppVersionBox.Text
        InstallArguments   = $c.InstallArgumentsBox.Text
        UninstallArguments = $c.UninstallArgumentsBox.Text
        TestHost           = [string]$c.TestHostCombo.SelectedItem.Tag
        TimeoutMinutes     = $c.TimeoutBox.Text
        AllowNetwork       = [bool]$c.AllowNetworkCheck.IsChecked
        Force              = [bool]$c.ForceCheck.IsChecked
        AIFix              = $c.AIAutoFixCheck.Visibility -eq 'Visible' -and [bool]$c.AIAutoFixCheck.IsChecked
    }
    $problems = $null
    $parameters = ConvertTo-SWGuiRunParameter -InstallerInfo $info -Form $form -AISuggestion $Gui.State.AISuggestion -ErrorAction SilentlyContinue -ErrorVariable problems
    if ($null -eq $parameters) {
        Show-SWGuiMessage -Gui $Gui -Message (@($problems | ForEach-Object { $_.ToString() }) -join [Environment]::NewLine) -Icon Warning
        return
    }

    if ($parameters.TestHost -eq 'Local') {
        $sure = Show-SWGuiMessage -Gui $Gui -YesNo -Icon Warning -Message ('The Local test host really installs and uninstalls the app on THIS machine. Use it only on a disposable virtual machine.' + [Environment]::NewLine + [Environment]::NewLine + 'Test on this machine?')
        if (-not $sure) {
            return
        }
    }

    $Gui.State.Settings.OutputPath = $parameters.OutputPath
    $Gui.State.Settings.TestHost = $form.TestHost
    if ($parameters.ContainsKey('TimeoutMinutes')) {
        $Gui.State.Settings.TimeoutMinutes = $parameters.TimeoutMinutes
    }
    $Gui.State.Settings.AllowNetwork = $form.AllowNetwork
    if ($c.AIAutoFixCheck.Visibility -eq 'Visible') {
        $Gui.State.Settings.AIAutoFix = [bool]$c.AIAutoFixCheck.IsChecked
    }
    try {
        Set-SWSetting -Setting $Gui.State.Settings -ErrorAction Stop
    }
    catch {
        Write-Verbose "The settings were not saved: $($_.Exception.Message)"
    }

    $c.LogBox.Clear()
    $c.ResultGroup.Visibility = 'Collapsed'
    $c.AIFixPanel.Visibility = 'Collapsed'
    $Gui.State.AIFixAvailable = $false
    $c.RunProgress.IsIndeterminate = $false
    $c.RunProgress.Value = 0
    $c.ProgressText.Text = 'Starting.'
    $c.FooterText.Text = 'Packaging and testing. You can keep using other apps; the window updates as it goes.'
    $Gui.State.Result = $null
    $Gui.State.TaskKind = 'Run'
    $Gui.State.Task = Start-SWBackgroundTask -Script 'param($Parameters) Invoke-Silentwrap @Parameters' -ArgumentList @(, $parameters)
    Set-SWGuiBusy -Gui $Gui -Busy $true
    $Gui.Timer.Start()
}

function Receive-SWGuiTask {
    <#
    .SYNOPSIS
    Passes what the background task wrote to the window; runs on every timer tick.

    .PARAMETER Gui
    The window state from Show-Silentwrap.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Gui
    )

    $task = $Gui.State.Task
    if ($null -eq $task) {
        $Gui.Timer.Stop()
        return
    }
    $c = $Gui.Controls
    $update = Receive-SWBackgroundTask -Task $task

    if ($Gui.State.TaskKind -eq 'Run') {
        foreach ($message in $update.Messages) {
            $c.LogBox.AppendText($message.Text + [Environment]::NewLine)
            if ($message.Text -match '^\[(\d)/5\]\s+(\S+)') {
                $step = [int]$Matches[1]
                $c.RunProgress.IsIndeterminate = ($step -eq 3)
                $c.RunProgress.Value = ($step - 1) * 20
                $c.ProgressText.Text = ('Step {0} of 5: {1}' -f $step, $Matches[2])
            }
        }
        if ($update.Messages.Count -gt 0) {
            $c.LogBox.ScrollToEnd()
        }
        if ($null -ne $update.Progress -and $update.Progress.RecordType -ne 'Completed') {
            $text = $update.Progress.StatusDescription
            if ($update.Progress.CurrentOperation) {
                $text = '{0} ({1})' -f $text, $update.Progress.CurrentOperation
            }
            $c.ProgressText.Text = $text
        }
    }

    if (-not $update.Finished) {
        return
    }
    $Gui.Timer.Stop()
    $Gui.State.Task = $null
    $kind = $Gui.State.TaskKind
    $Gui.State.TaskKind = $null

    if ($kind -in @('AI', 'AIFix')) {
        $suggestion = @($update.Output | Where-Object { $_ -and $_.PSObject.TypeNames -contains 'Silentwrap.AISuggestion' })
        $first = $null
        if ($suggestion.Count -gt 0) {
            $first = $suggestion[0]
        }
        Show-SWGuiAISuggestion -Gui $Gui -Suggestion $first -Errors @($update.Errors)
        if ($kind -eq 'AIFix') {
            Update-SWGuiAIFixPanel -Gui $Gui
            $c.AIFixText.Text = $c.AISuggestionTitle.Text + [Environment]::NewLine + $c.AISuggestionText.Text
        }
        Set-SWGuiBusy -Gui $Gui -Busy $false
        return
    }
    if ($kind -eq 'AITest') {
        $result = @($update.Output | Where-Object { $_ -and $_.PSObject.TypeNames -contains 'Silentwrap.AIConfiguration' })
        if ($result.Count -gt 0) {
            $c.AIStatusText.Text = 'Connection: ' + $result[0].Connection
        }
        else {
            $c.AIStatusText.Text = 'Connection test failed: ' + (@($update.Errors) -join ' ')
        }
        $c.FooterText.Text = 'Ready.'
        Set-SWGuiBusy -Gui $Gui -Busy $false
        return
    }
    if ($kind -eq 'Identify') {
        $info = @($update.Output | Where-Object { $_ -and $_.PSObject.TypeNames -contains 'Silentwrap.InstallerInfo' })
        if ($info.Count -gt 0) {
            Show-SWGuiInstallerInfo -Gui $Gui -Info $info[0]
        }
        else {
            $c.IdentifyStatusText.Text = 'Could not read the installer.'
            $c.FooterText.Text = 'Ready.'
            Show-SWGuiMessage -Gui $Gui -Icon Error -Message ('Silentwrap could not read the installer.' + [Environment]::NewLine + (@($update.Errors) -join [Environment]::NewLine))
        }
        Set-SWGuiBusy -Gui $Gui -Busy $false
        return
    }

    $result = @($update.Output | Where-Object { $_ -and $_.PSObject.TypeNames -contains 'Silentwrap.Result' })
    if ($result.Count -gt 0) {
        $Gui.State.Result = $result[0]
    }
    if ($null -ne $Gui.State.AISuggestion -and [string](Get-SWPropertyValue $Gui.State.AISuggestion 'Purpose') -eq 'Fix') {
        # A fix is used once; asking again gives a new one based on this test.
        $Gui.State.AISuggestion = $null
        $c.AISuggestionBanner.Visibility = 'Collapsed'
    }
    foreach ($problem in @($update.Errors)) {
        $c.LogBox.AppendText('ERROR: ' + $problem + [Environment]::NewLine)
    }
    $c.LogBox.ScrollToEnd()
    Show-SWGuiResult -Gui $Gui -Stopped $update.Stopped -Errors @($update.Errors)
    Set-SWGuiBusy -Gui $Gui -Busy $false
    Show-SWGuiHistory -Gui $Gui
}

function Show-SWGuiResult {
    <#
    .SYNOPSIS
    Shows whether the package passed, and turns on the buttons for what was made.

    .PARAMETER Gui
    The window state from Show-Silentwrap.

    .PARAMETER Stopped
    $true when the person cancelled the run.

    .PARAMETER Errors
    The errors the run wrote.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Gui,

        [bool]$Stopped,

        [string[]]$Errors = @()
    )

    $c = $Gui.Controls
    $brush = [System.Windows.Media.BrushConverter]::new()
    $result = $Gui.State.Result
    $c.RunProgress.IsIndeterminate = $false
    $c.ResultGroup.Visibility = 'Visible'

    if ($Stopped) {
        $c.ResultBanner.Background = $brush.ConvertFromString('#FFEDEDF1')
        $c.ResultTitle.Text = 'Cancelled'
        $c.ResultDetail.Text = 'The run was stopped and Windows Sandbox was closed. No .intunewin file was built.'
        $c.ProgressText.Text = 'Cancelled.'
    }
    elseif ($null -eq $result) {
        $c.ResultBanner.Background = $brush.ConvertFromString('#FFFDE7E7')
        $c.ResultTitle.Text = 'Silentwrap stopped'
        $c.ResultDetail.Text = (@($Errors | Where-Object { $_ }) -join [Environment]::NewLine)
        $c.ProgressText.Text = 'Stopped with an error.'
    }
    elseif ($result.Passed) {
        $c.RunProgress.Value = 100
        $c.ResultBanner.Background = $brush.ConvertFromString('#FFE7F6EC')
        $c.ResultTitle.Text = ('PASSED  {0} {1} is ready for Intune.' -f $result.AppName, $result.AppVersion)
        $c.ResultDetail.Text = ('The .intunewin file: {0}{1}The Intune settings are in intune.json, and the test report in report.md.' -f $result.IntuneWinPath, [Environment]::NewLine)
        $c.ProgressText.Text = 'Done.'
    }
    else {
        $c.RunProgress.Value = 100
        $c.ResultBanner.Background = $brush.ConvertFromString('#FFFDE7E7')
        $c.ResultTitle.Text = ('FAILED  {0}' -f $result.AppName)
        $c.ResultDetail.Text = ((@($result.Failures) -join [Environment]::NewLine) + [Environment]::NewLine + 'No .intunewin file was built. The report has the logs. You can change the switches and run the test again with "Replace an existing package folder" ticked.')
        if (@($result.AIFixes).Count -gt 0) {
            $c.ResultDetail.Text += [Environment]::NewLine + ('AI tried {0} fix(es) in this run; the report lists every attempt.' -f @($result.AIFixes | Where-Object { $_.Accepted }).Count)
        }
        $c.ProgressText.Text = 'Done.'
    }

    $hasResult = $null -ne $result
    $c.OpenFolderButton.IsEnabled = $hasResult -and $result.PackageRoot -and (Test-Path -LiteralPath $result.PackageRoot)
    $c.OpenReportButton.IsEnabled = $hasResult -and $result.ReportPath -and (Test-Path -LiteralPath $result.ReportPath)
    $c.CopyIntuneButton.IsEnabled = $hasResult -and $result.Passed -and $result.IntuneJsonPath -and (Test-Path -LiteralPath $result.IntuneJsonPath)
    $c.AIFixText.Text = ''
    Update-SWGuiAIFixPanel -Gui $Gui
    $c.FooterText.Text = 'Ready.'
}

function Show-SWGuiHistory {
    <#
    .SYNOPSIS
    Lists the packages in the output folder on the History tab.

    .PARAMETER Gui
    The window state from Show-Silentwrap.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Gui
    )

    $c = $Gui.Controls
    $folder = $c.OutputPathBox.Text.Trim().Trim('"')
    if (-not $folder) {
        $c.HistoryFolderText.Text = 'Choose an output folder on the Package tab.'
        $c.HistoryGrid.ItemsSource = $null
        return
    }
    $items = @(Get-SWPackageHistory -OutputPath $folder)
    $c.HistoryFolderText.Text = ('{0} package(s) in {1}' -f $items.Count, $folder)
    $c.HistoryGrid.ItemsSource = $items
}
