# The Home page of the Silentwrap window (Show-Silentwrap): three ways to
# start, and whether this PC is ready to test. See Invoke-SWGuiAction.ps1 for
# the $Gui hashtable.

function Initialize-SWGuiHome {
    <#
    .SYNOPSIS
    Connects the buttons of the Home page.

    .PARAMETER Gui
    The window state from Show-Silentwrap.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Gui
    )

    # Handlers run while the window is open, inside Show-Silentwrap, where $gui is defined.
    $c = $Gui.Controls
    $c.HomeCatalogButton.Add_Click({
            $gui.Controls.MainTabs.SelectedItem = $gui.Controls.CatalogTab
        })
    $c.HomeInstallerButton.Add_Click({
            Invoke-SWGuiAction -Gui $gui -Action { Select-SWGuiInstaller -Gui $gui }
        })
    $c.HomeScanButton.Add_Click({
            Invoke-SWGuiAction -Gui $gui -Action {
                $gui.Controls.MainTabs.SelectedItem = $gui.Controls.CatalogTab
                Invoke-SWGuiCatalogTask -Gui $gui -Kind 'CatalogScan'
            }
        })
    $c.SetupCheckButton.Add_Click({
            Invoke-SWGuiAction -Gui $gui -Action { Start-SWGuiSetupCheck -Gui $gui }
        })
    $c.SetupFixButton.Add_Click({
            Invoke-SWGuiAction -Gui $gui -Action { Invoke-SWGuiEnableSandbox -Gui $gui }
        })
}

function Select-SWGuiInstaller {
    <#
    .SYNOPSIS
    Asks for an installer file, then reads it on the Package an app page.

    .PARAMETER Gui
    The window state from Show-Silentwrap.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Gui
    )

    $dialog = New-Object -TypeName Microsoft.Win32.OpenFileDialog
    $dialog.Title = 'Choose an installer'
    $dialog.Filter = 'Installers (*.msi;*.exe)|*.msi;*.exe|All files (*.*)|*.*'
    if ($dialog.ShowDialog($Gui.Window)) {
        $Gui.Controls.MainTabs.SelectedItem = $Gui.Controls.PackageTab
        $Gui.Controls.InstallerPathBox.Text = $dialog.FileName
        Invoke-SWGuiIdentify -Gui $Gui
    }
}

function Start-SWGuiSetupCheck {
    <#
    .SYNOPSIS
    Starts checking whether this PC can run the test, in the background.

    .PARAMETER Gui
    The window state from Show-Silentwrap.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Gui
    )

    if ($null -ne $Gui.State.SetupTask -or -not $PSCmdlet.ShouldProcess('this PC', 'Check')) {
        return
    }
    $c = $Gui.Controls
    $c.SetupBanner.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString('#FFEFF3FB')
    $c.SetupTitle.Text = 'Checking this PC...'
    $c.SetupText.Visibility = 'Collapsed'
    $c.SetupFixButton.Visibility = 'Collapsed'
    $c.SetupCheckButton.IsEnabled = $false
    $Gui.State.SetupTask = Start-SWBackgroundTask -Script 'Test-SWPrerequisite'
    $Gui.Timer.Start()
}

function Receive-SWGuiSetupTask {
    <#
    .SYNOPSIS
    Shows the result of the check of this PC once it has finished; runs on every timer tick.

    .PARAMETER Gui
    The window state from Show-Silentwrap.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Gui
    )

    if ($null -eq $Gui.State.SetupTask) {
        return
    }
    $update = Receive-SWBackgroundTask -Task $Gui.State.SetupTask
    if (-not $update.Finished) {
        return
    }
    $Gui.State.SetupTask = $null
    $checks = @($update.Output | Where-Object { $_ -and $_.PSObject.TypeNames -contains 'Silentwrap.Prerequisite' })
    $summary = ConvertTo-SWSetupSummary -Check $checks
    $Gui.State.Setup = $summary

    $c = $Gui.Controls
    $color = '#FFE7F6EC'
    if ($summary.State -eq 'Blocked') {
        $color = '#FFFDE7E7'
    }
    elseif ($summary.State -ne 'Ready') {
        $color = '#FFFFF4DC'
    }
    $c.SetupBanner.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString($color)
    $c.SetupTitle.Text = $summary.Title
    $c.SetupText.Text = $summary.Text
    $c.SetupText.Visibility = 'Visible'
    if ($summary.CanTurnOnSandbox) {
        $c.SetupFixButton.Visibility = 'Visible'
    }
    $c.SetupCheckButton.IsEnabled = $true
}

function Invoke-SWGuiEnableSandbox {
    <#
    .SYNOPSIS
    Offers to turn on Windows Sandbox, or says why this PC can't run it.

    .DESCRIPTION
    Turning on a Windows feature is the one setup step that needs
    administrator rights, so Windows shows its permission prompt.

    .PARAMETER Gui
    The window state from Show-Silentwrap.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Gui
    )

    $setup = $Gui.State.Setup
    if ($null -ne $setup -and $setup.State -eq 'Blocked') {
        Show-SWGuiMessage -Gui $Gui -Icon Warning -Message ($setup.Title + [Environment]::NewLine + [Environment]::NewLine + $setup.Text)
        return
    }
    $newLine = [Environment]::NewLine
    $enable = Show-SWGuiMessage -Gui $Gui -YesNo -Icon Question -Message ('Windows Sandbox is not turned on on this PC, and Silentwrap tests every package in it.' + $newLine + $newLine + 'Turn it on now? Windows asks for administrator permission once, and you need to restart the PC afterwards.')
    if (-not $enable) {
        return
    }
    $started = Start-SWElevatedPowerShell -NoExit -Command "Write-Host 'Turning on Windows Sandbox. This takes a few minutes.'; try { Enable-WindowsOptionalFeature -Online -FeatureName 'Containers-DisposableClientVM' -All -NoRestart -ErrorAction Stop | Out-Null; Write-Host ''; Write-Host 'Done. Restart the PC, then open Silentwrap again.' -ForegroundColor Green } catch { Write-Host ''; Write-Host ('Windows Sandbox was not turned on: ' + `$_.Exception.Message) -ForegroundColor Red }"
    if ($started) {
        $Gui.Controls.FooterText.Text = 'Turning on Windows Sandbox in another window. Restart the PC when it says Done.'
    }
    else {
        Show-SWGuiMessage -Gui $Gui -Icon Information -Message 'Windows Sandbox was not turned on. You can also turn on "Windows Sandbox" yourself: search for "Turn Windows features on or off" in the Start menu.'
    }
}
