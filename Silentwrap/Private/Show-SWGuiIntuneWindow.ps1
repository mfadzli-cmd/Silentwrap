function Show-SWGuiIntuneWindow {
    <#
    .SYNOPSIS
    Opens the window that explains how to add a proven package to Intune.

    .DESCRIPTION
    Shows the steps in the Intune admin center and every value to enter, each
    with a Copy button. Silentwrap itself uploads nothing.

    .PARAMETER Gui
    The window state from Show-Silentwrap.

    .PARAMETER PackageRoot
    The package folder, which has intune.json.

    .PARAMETER IntuneWinPath
    The .intunewin file.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Gui,

        [Parameter(Mandatory)]
        [string]$PackageRoot,

        [Parameter(Mandatory)]
        [string]$IntuneWinPath
    )

    $jsonPath = Join-Path -Path $PackageRoot -ChildPath 'intune.json'
    if (-not (Test-Path -LiteralPath $jsonPath -PathType Leaf)) {
        throw "The Intune settings are missing: '$jsonPath' does not exist. Package the app again."
    }
    $app = Get-SWPropertyValue (Get-Content -LiteralPath $jsonPath -Raw | ConvertFrom-Json) 'win32LobApp'
    $loaded = Import-SWGuiWindow -XamlPath (Join-Path -Path $script:SWModuleRoot -ChildPath 'Gui/IntuneWindow.xaml')
    $dialog = @{ Window = $loaded.Window; Controls = $loaded.Controls; IntuneWinPath = $IntuneWinPath }
    $dialog.Window.Owner = $Gui.Window
    $dialog.Window.Icon = $Gui.Window.Icon
    $c = $dialog.Controls
    $c.IntuneTitle.Text = ('Add {0} {1} to Intune' -f (Get-SWPropertyValue $app 'displayName'), (Get-SWPropertyValue $app 'displayVersion'))
    $c.IntuneFileText.Text = ('Click Select app package file and choose: {0}' -f $IntuneWinPath)
    $c.IntuneFieldList.ItemsSource = @(ConvertTo-SWIntuneField -IntuneApp $app)

    $c.IntuneOpenButton.Add_Click({
            Invoke-SWGuiAction -Gui $dialog -Action { Start-Process -FilePath 'https://intune.microsoft.com/' }
        })
    $c.IntuneShowFileButton.Add_Click({
            Invoke-SWGuiAction -Gui $dialog -Action {
                Start-Process -FilePath 'explorer.exe' -ArgumentList ('/select,"{0}"' -f $dialog.IntuneWinPath)
            }
        })
    $c.IntuneCopyPathButton.Add_Click({
            Invoke-SWGuiAction -Gui $dialog -Action {
                [System.Windows.Clipboard]::SetText($dialog.IntuneWinPath)
                $dialog.Controls.IntuneCopiedText.Text = 'Copied: path of the .intunewin file'
            }
        })
    # One handler for all Copy buttons; each button's Tag is its row.
    $c.IntuneFieldList.AddHandler([System.Windows.Controls.Button]::ClickEvent, [System.Windows.RoutedEventHandler] {
            $clickEvent = $args[1]
            Invoke-SWGuiAction -Gui $dialog -Action {
                $row = $clickEvent.OriginalSource.Tag
                if ($row) {
                    [System.Windows.Clipboard]::SetText([string]$row.Value)
                    $dialog.Controls.IntuneCopiedText.Text = ('Copied: {0}' -f $row.Label)
                }
            }
        })
    [void]$dialog.Window.ShowDialog()
}
