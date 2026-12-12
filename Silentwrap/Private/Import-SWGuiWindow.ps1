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
    foreach ($node in $xaml.SelectNodes('//*[@x:Name]', $namespace)) {
        $name = $node.GetAttribute('Name', 'http://schemas.microsoft.com/winfx/2006/xaml')
        $controls[$name] = $window.FindName($name)
    }

    return @{
        Window   = $window
        Controls = $controls
    }
}
