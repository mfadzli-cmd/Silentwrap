# The App catalog tab of the Silentwrap window (Show-Silentwrap).
#
# Like the rest of the window, every lookup, scan and download runs in a
# background task (Start-SWBackgroundTask), and Receive-SWGuiTask hands the
# result to Receive-SWGuiCatalogTask. The functions take the $Gui hashtable
# that Show-Silentwrap builds.

function Initialize-SWGuiCatalog {
    <#
    .SYNOPSIS
    Fills the App catalog tab and connects its buttons.

    .DESCRIPTION
    The catalog is read from the module, so the tab works offline. Latest
    versions show where an earlier lookup is cached.

    .PARAMETER Gui
    The window state from Show-Silentwrap.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Gui
    )

    $c = $Gui.Controls
    $rows = New-Object -TypeName System.Collections.Generic.List[object]
    foreach ($app in Get-SWCatalogApp) {
        $rows.Add([pscustomobject]([ordered]@{
                    Id               = $app.Id
                    Name             = $app.Name
                    Publisher        = $app.Publisher
                    Category         = $app.Category
                    InstalledVersion = ''
                    LatestVersion    = $app.LatestVersion
                    DisplayVersion   = ''
                    Status           = ''
                    Detail           = ''
                }))
    }
    $Gui.State.CatalogRows = $rows
    $Gui.State.CatalogScanned = $false
    $Gui.State.CatalogFile = $null

    $c.CatalogCategoryCombo.Items.Clear()
    [void]$c.CatalogCategoryCombo.Items.Add('All categories')
    foreach ($category in @($rows | ForEach-Object { $_.Category } | Select-Object -Unique)) {
        [void]$c.CatalogCategoryCombo.Items.Add($category)
    }
    $c.CatalogCategoryCombo.SelectedIndex = 0
    $c.CatalogInstalledOnlyCheck.IsEnabled = $false
    $c.CatalogStatusText.Text = ('{0} apps. Select one and click Download and package, or scan this PC to see what is installed and out of date.' -f $rows.Count)
    Show-SWGuiCatalog -Gui $Gui

    # Handlers run while the window is open, inside Show-Silentwrap, where $gui is defined.
    $c.CatalogSearchBox.Add_TextChanged({
            Invoke-SWGuiAction -Gui $gui -Action { Show-SWGuiCatalog -Gui $gui }
        })
    $c.CatalogCategoryCombo.Add_SelectionChanged({
            Invoke-SWGuiAction -Gui $gui -Action { Show-SWGuiCatalog -Gui $gui }
        })
    $c.CatalogInstalledOnlyCheck.Add_Click({
            Invoke-SWGuiAction -Gui $gui -Action { Show-SWGuiCatalog -Gui $gui }
        })
    $c.CatalogScanButton.Add_Click({
            Invoke-SWGuiAction -Gui $gui -Action { Invoke-SWGuiCatalogTask -Gui $gui -Kind 'CatalogScan' }
        })
    $c.CatalogCheckButton.Add_Click({
            Invoke-SWGuiAction -Gui $gui -Action { Invoke-SWGuiCatalogTask -Gui $gui -Kind 'CatalogCheck' }
        })
    $c.CatalogPackageButton.Add_Click({
            Invoke-SWGuiAction -Gui $gui -Action { Invoke-SWGuiCatalogTask -Gui $gui -Kind 'CatalogDownload' }
        })
    $c.CatalogGrid.Add_MouseDoubleClick({
            Invoke-SWGuiAction -Gui $gui -Action {
                if ($gui.Controls.CatalogGrid.SelectedItem -and -not $gui.State.Task) {
                    Invoke-SWGuiCatalogTask -Gui $gui -Kind 'CatalogDownload'
                }
            }
        })
}

function Show-SWGuiCatalog {
    <#
    .SYNOPSIS
    Shows the catalog rows that match the search, the category and the "only on this PC" box.

    .PARAMETER Gui
    The window state from Show-Silentwrap.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Gui
    )

    $c = $Gui.Controls
    $search = $c.CatalogSearchBox.Text.Trim()
    $category = [string]$c.CatalogCategoryCombo.SelectedItem
    $installedOnly = [bool]$c.CatalogInstalledOnlyCheck.IsChecked
    $selectedId = $null
    if ($c.CatalogGrid.SelectedItem) {
        $selectedId = $c.CatalogGrid.SelectedItem.Id
    }

    $order = @{ 'Update available' = 0; 'Lookup failed' = 1; 'Not checked' = 2; 'Newer than catalog' = 3; 'Up to date' = 4 }
    $visible = @(
        foreach ($row in $Gui.State.CatalogRows) {
            if ($search -and -not ($row.Name -like "*$search*" -or $row.Id -like "*$search*" -or $row.Publisher -like "*$search*")) {
                continue
            }
            if ($category -and $category -ne 'All categories' -and $row.Category -ne $category) {
                continue
            }
            if ($installedOnly -and -not $row.InstalledVersion) {
                continue
            }
            $row
        }
    )
    if ($Gui.State.CatalogScanned) {
        # Apps on this PC first, those with an update at the top.
        $visible = @($visible | Sort-Object -Property @{ Expression = { if ($order.ContainsKey($_.Status)) { $order[$_.Status] } else { 9 } } }, Name)
    }
    $c.CatalogGrid.ItemsSource = $visible
    if ($selectedId) {
        foreach ($row in $visible) {
            if ($row.Id -eq $selectedId) {
                $c.CatalogGrid.SelectedItem = $row
                break
            }
        }
    }
}

function Invoke-SWGuiCatalogTask {
    <#
    .SYNOPSIS
    Starts a scan, a version check, or a download of the selected catalog app, in the background.

    .PARAMETER Gui
    The window state from Show-Silentwrap.

    .PARAMETER Kind
    CatalogScan, CatalogCheck or CatalogDownload.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Gui,

        [Parameter(Mandatory)]
        [ValidateSet('CatalogScan', 'CatalogCheck', 'CatalogDownload')]
        [string]$Kind
    )

    if ($Gui.State.Task) {
        return
    }
    $c = $Gui.Controls
    $architecture = [string]$c.CatalogArchitectureCombo.SelectedItem.Tag
    if (-not $architecture) {
        $architecture = 'x64'
    }

    if ($Kind -eq 'CatalogScan') {
        $c.CatalogStatusText.Text = 'Reading the apps installed on this PC, then looking up their newest versions in the winget catalog...'
        $Gui.State.Task = Start-SWBackgroundTask -Script 'param($Architecture) Get-SWInstalledApp -CheckLatest -Architecture $Architecture' -ArgumentList @($architecture)
    }
    else {
        $row = $c.CatalogGrid.SelectedItem
        if (-not $row) {
            Show-SWGuiMessage -Gui $Gui -Message 'Select an app in the list first.' -Icon Information
            return
        }
        if ($Kind -eq 'CatalogCheck') {
            $c.CatalogStatusText.Text = ('Looking up the newest version of {0}...' -f $row.Name)
            $Gui.State.Task = Start-SWBackgroundTask -Script 'param($Id, $Architecture) Get-SWCatalogInstaller -Id $Id -Architecture $Architecture -Refresh' -ArgumentList @($row.Id, $architecture)
        }
        else {
            $c.CatalogStatusText.Text = ('Downloading the newest {0} from the vendor and checking its SHA-256. Large apps take a few minutes...' -f $row.Name)
            $Gui.State.Task = Start-SWBackgroundTask -Script 'param($Id, $Architecture) Save-SWCatalogInstaller -Id $Id -Architecture $Architecture' -ArgumentList @($row.Id, $architecture)
        }
    }
    $c.FooterText.Text = $c.CatalogStatusText.Text
    $Gui.State.TaskKind = $Kind
    Set-SWGuiBusy -Gui $Gui -Busy $true
    $Gui.Timer.Start()
}

function Show-SWGuiCatalogProgress {
    <#
    .SYNOPSIS
    Shows the progress of a running catalog task.

    .PARAMETER Gui
    The window state from Show-Silentwrap.

    .PARAMETER Update
    What Receive-SWBackgroundTask returned.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Gui,

        [Parameter(Mandatory)]
        [object]$Update
    )

    if ($null -ne $Update.Progress -and $Update.Progress.RecordType -ne 'Completed' -and $Update.Progress.StatusDescription) {
        $Gui.Controls.CatalogStatusText.Text = ('Looking up the newest version of {0}...' -f $Update.Progress.StatusDescription)
    }
}

function Get-SWGuiCatalogStatus {
    <#
    .SYNOPSIS
    Compares a catalog row's installed version with its latest one, as Get-SWInstalledApp does.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Gui,

        [Parameter(Mandatory)]
        [object]$Row
    )

    if (-not $Row.InstalledVersion) {
        if ($Gui.State.CatalogScanned) {
            return 'Not on this PC'
        }
        return ''
    }
    $latest = $Row.DisplayVersion
    if (-not $latest) {
        $latest = $Row.LatestVersion
    }
    if (-not $latest) {
        return 'Not checked'
    }
    switch (Compare-SWVersion -Version $Row.InstalledVersion -Other $latest) {
        -1 { return 'Update available' }
        0 { return 'Up to date' }
        1 { return 'Newer than catalog' }
    }
    return 'Not checked'
}

function Receive-SWGuiCatalogTask {
    <#
    .SYNOPSIS
    Shows the result of a finished catalog task.

    .DESCRIPTION
    A scan fills the On this PC, Latest and Status columns. A finished
    download opens the installer on the Package an app page and reads it.

    .PARAMETER Gui
    The window state from Show-Silentwrap.

    .PARAMETER Kind
    CatalogScan, CatalogCheck or CatalogDownload.

    .PARAMETER Update
    What Receive-SWBackgroundTask returned.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Gui,

        [Parameter(Mandatory)]
        [string]$Kind,

        [Parameter(Mandatory)]
        [object]$Update
    )

    $c = $Gui.Controls
    $c.FooterText.Text = 'Ready.'
    $errors = @($Update.Errors | Where-Object { $_ })
    $byId = @{}
    foreach ($row in $Gui.State.CatalogRows) {
        $byId[$row.Id] = $row
    }

    if ($Update.Stopped) {
        $c.CatalogStatusText.Text = 'Stopped.'
        return
    }

    switch ($Kind) {
        'CatalogScan' {
            $found = @($Update.Output | Where-Object { $_ -and $_.PSObject.TypeNames -contains 'Silentwrap.InstalledApp' })
            if ($found.Count -eq 0 -and $errors.Count -gt 0) {
                $c.CatalogStatusText.Text = 'The scan failed: ' + ($errors -join ' ')
                return
            }
            $Gui.State.CatalogScanned = $true
            # A filter left from earlier would hide the updates.
            $c.CatalogSearchBox.Text = ''
            $c.CatalogCategoryCombo.SelectedIndex = 0
            foreach ($row in $Gui.State.CatalogRows) {
                $row.InstalledVersion = ''
                $row.Status = 'Not on this PC'
                $row.Detail = ''
            }
            foreach ($app in $found) {
                if (-not $app.CatalogId -or -not $byId.ContainsKey($app.CatalogId)) {
                    continue
                }
                $row = $byId[$app.CatalogId]
                $row.InstalledVersion = [string]$app.InstalledVersion
                if ($app.LatestVersion) {
                    $row.LatestVersion = [string]$app.LatestVersion
                }
                $row.Status = [string]$app.Status
                $row.Detail = [string]$app.Detail
            }
            $updates = @($found | Where-Object { $_.Status -eq 'Update available' })
            $failed = @($found | Where-Object { $_.Status -eq 'Lookup failed' })
            $text = '{0} of these apps are on this PC, and {1} have a newer version.' -f $found.Count, $updates.Count
            if ($updates.Count -gt 0) {
                $text += ' The updates are at the top: select one and click Download and package.'
            }
            if ($failed.Count -gt 0) {
                $text += ' ' + ('{0} could not be looked up: {1}' -f $failed.Count, $failed[0].Detail)
            }
            $c.CatalogStatusText.Text = $text
            $c.CatalogInstalledOnlyCheck.IsEnabled = $true
            Show-SWGuiCatalog -Gui $Gui
        }
        'CatalogCheck' {
            $installer = @($Update.Output | Where-Object { $_ -and $_.PSObject.TypeNames -contains 'Silentwrap.CatalogInstaller' })
            if ($installer.Count -eq 0) {
                $c.CatalogStatusText.Text = 'The lookup failed: ' + ($errors -join ' ')
                return
            }
            $found = $installer[0]
            if ($byId.ContainsKey($found.Id)) {
                $row = $byId[$found.Id]
                $row.LatestVersion = [string]$found.Version
                $row.DisplayVersion = [string](Get-SWPropertyValue $found 'DisplayVersion')
                $row.Status = Get-SWGuiCatalogStatus -Gui $Gui -Row $row
            }
            $text = ('{0} {1}: {2} installer ({3}, {4}) from {5}' -f $found.Name, $found.Version, $found.InstallerKind, $found.Architecture, $found.Scope, ([uri]$found.InstallerUrl).Host)
            foreach ($note in @($found.Notes | Where-Object { $_ })) {
                $text += ' ' + $note
            }
            $c.CatalogStatusText.Text = $text
            Show-SWGuiCatalog -Gui $Gui
        }
        'CatalogDownload' {
            $download = @($Update.Output | Where-Object { $_ -and $_.PSObject.TypeNames -contains 'Silentwrap.CatalogDownload' })
            if ($download.Count -eq 0) {
                $c.CatalogStatusText.Text = 'The download failed.'
                Show-SWGuiMessage -Gui $Gui -Icon Error -Message ('Silentwrap could not download the installer.' + [Environment]::NewLine + ($errors -join [Environment]::NewLine))
                return
            }
            $file = $download[0]
            $Gui.State.CatalogFile = $file
            if ($byId.ContainsKey($file.Id)) {
                $byId[$file.Id].LatestVersion = [string]$file.Version
                $byId[$file.Id].Status = Get-SWGuiCatalogStatus -Gui $Gui -Row $byId[$file.Id]
            }
            Show-SWGuiCatalog -Gui $Gui
            $c.CatalogStatusText.Text = ('Downloaded {0} {1} from {2}. Its SHA-256 matches the winget catalog. It is open under Package an app.' -f $file.Name, $file.Version, ([uri]$file.InstallerUrl).Host)
            $c.MainTabs.SelectedItem = $c.PackageTab
            $c.InstallerPathBox.Text = [string]$file.Path
            Invoke-SWGuiIdentify -Gui $Gui
        }
    }
}

function Show-SWGuiCatalogSource {
    <#
    .SYNOPSIS
    Adds what the catalog knows to the Review step, when the installer came from the catalog.

    .DESCRIPTION
    Records where the file came from in the evidence. For an installer
    Silentwrap doesn't recognise, it fills in the silent switches from the
    winget manifest, which the person can change and the test proves. For one
    it recognises, Silentwrap's own switches stay.

    .PARAMETER Gui
    The window state from Show-Silentwrap.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Gui
    )

    $c = $Gui.Controls
    $file = $Gui.State.CatalogFile
    $info = $Gui.State.Info
    if ($null -eq $file -or $null -eq $info -or [string]$info.Path -ne [string]$file.Path) {
        return
    }

    $lines = @(
        ('Source: the winget catalog''s {0} {1}, downloaded from {2}' -f $file.Id, $file.Version, $file.InstallerUrl)
        ('The SHA-256 matches the winget manifest: {0}' -f $file.ManifestUrl)
    )
    $c.EvidenceBox.Text = (($lines -join [Environment]::NewLine) + [Environment]::NewLine + $c.EvidenceBox.Text).TrimEnd()

    if (-not $c.AppNameBox.Text.Trim()) {
        $c.AppNameBox.Text = [string]$file.Name
    }
    if (-not $c.AppVendorBox.Text.Trim()) {
        $c.AppVendorBox.Text = [string]$file.Publisher
    }
    if (-not $c.AppVersionBox.Text.Trim()) {
        $c.AppVersionBox.Text = [string]$file.Version
    }
    if ([string]$info.InstallerType -eq 'Unknown' -and $file.SilentArguments -and -not $c.InstallArgumentsBox.Text.Trim()) {
        $c.InstallArgumentsBox.Text = [string]$file.SilentArguments
        $c.SwitchesHintText.Text = 'The install switches are from the winget catalog''s manifest for this app. Add the uninstall switches if the uninstaller needs them. The test proves them.'
        $c.DetectionText.Text = 'Silentwrap does not know this kind of installer, but the winget catalog lists its silent switches, so they are filled in. The test shows whether they work.'
        $c.IdentifyStatusText.Text = 'Done. Check the details below.'
    }
    $c.FooterText.Text = ('{0} {1} from the catalog: review the details, then package and test.' -f $file.Name, $file.Version)
}
