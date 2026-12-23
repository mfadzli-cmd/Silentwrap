function Import-SWGuiWindow {
    <#
    .SYNOPSIS
    Loads the Silentwrap window from its XAML file.

    .DESCRIPTION
    Returns a hashtable with the Window and a Controls hashtable that has
    every element with an x:Name, by name. Needs Windows and an STA thread,
    like every WPF window.

    .PARAMETER XamlPath
    The XAML file. Defaults to Gui/MainWindow.xaml in the module.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [string]$XamlPath = (Join-Path -Path $script:SWModuleRoot -ChildPath 'Gui/MainWindow.xaml')
    )

    Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

    [xml]$xaml = Get-Content -LiteralPath $XamlPath -Raw
    $reader = New-Object -TypeName System.Xml.XmlNodeReader -ArgumentList $xaml
    $window = [System.Windows.Markup.XamlReader]::Load($reader)

    $namespace = New-Object -TypeName System.Xml.XmlNamespaceManager -ArgumentList $xaml.NameTable
    $namespace.AddNamespace('x', 'http://schemas.microsoft.com/winfx/2006/xaml')
    $controls = @{}
    # Names inside a template belong to each copy of it, not to the window.
    foreach ($node in $xaml.SelectNodes('//*[@x:Name][not(ancestor::*[local-name()="ControlTemplate" or local-name()="DataTemplate"])]', $namespace)) {
        $name = $node.GetAttribute('Name', 'http://schemas.microsoft.com/winfx/2006/xaml')
        $controls[$name] = $window.FindName($name)
    }

    $iconPath = Join-Path -Path $script:SWModuleRoot -ChildPath 'Gui/Silentwrap.ico'
    if (Test-Path -LiteralPath $iconPath -PathType Leaf) {
        $window.Icon = [System.Windows.Media.Imaging.BitmapFrame]::Create([uri]$iconPath)
    }

    # On a small laptop screen, start no larger than the space above the taskbar.
    $area = [System.Windows.SystemParameters]::WorkArea
    $window.MinWidth = [math]::Min($window.MinWidth, $area.Width)
    $window.MinHeight = [math]::Min($window.MinHeight, $area.Height)
    $window.Width = [math]::Min($window.Width, $area.Width)
    $window.Height = [math]::Min($window.Height, $area.Height)

    return @{
        Window   = $window
        Controls = $controls
    }
}
