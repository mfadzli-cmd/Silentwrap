<#
.SYNOPSIS
Uses the real Silentwrap window like a person would, and takes screenshots.

.DESCRIPTION
Starts Silentwrap, clicks through it with Windows UI Automation and checks
what it shows:

1. Home: the check of this PC finishes with an answer.
2. App catalog: finds VLC, downloads it from the vendor and opens it on the
   Package an app page.
3. Package and test: installs and uninstalls VLC for real, and must pass.
4. Add to Intune: lists the values, and Copy puts one on the clipboard.
5. My packages lists the package.
6. An installer Silentwrap doesn't know asks for the switches.
7. Find apps to update scans this PC.

It installs an app on the machine it runs on, so it runs only where
SILENTWRAP_DISPOSABLE_MACHINE=1 is set, such as GitHub's runners, and it
needs a signed-in desktop. Run it in Windows PowerShell 5.1.

.PARAMETER ShortcutPath
Starts Silentwrap from this shortcut, to test the installed app. Without it,
the window opens from the repository.

.PARAMETER OutputPath
Where the screenshots and the test package go.
#>
[CmdletBinding()]
param(
    [string]$ShortcutPath,

    [string]$OutputPath = (Join-Path ([System.IO.Path]::GetTempPath()) 'silentwrap-gui')
)

$ErrorActionPreference = 'Stop'
if ($env:SILENTWRAP_DISPOSABLE_MACHINE -ne '1') {
    throw 'This test installs an app on this machine. It runs only where SILENTWRAP_DISPOSABLE_MACHINE=1 is set.'
}
$root = Split-Path -Path $PSScriptRoot -Parent
$shots = Join-Path $OutputPath 'screenshots'
New-Item -ItemType Directory -Path $shots -Force | Out-Null

Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Drawing, System.Windows.Forms
Add-Type -Namespace SilentwrapTest -Name Native -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr window, IntPtr target, uint flags);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr window, int[] rectangle);
[DllImport("user32.dll")] public static extern bool PostMessage(IntPtr window, uint message, IntPtr first, IntPtr second);
[DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr window, int attribute, int[] rectangle, int size);
'@

$automation = [System.Windows.Automation.AutomationElement]
# Search every element, also the ones a screen reader would skip.
$cache = New-Object System.Windows.Automation.CacheRequest
$cache.TreeFilter = [System.Windows.Automation.Automation]::RawViewCondition
$cache.Push()
$descendants = [System.Windows.Automation.TreeScope]::Descendants
$children = [System.Windows.Automation.TreeScope]::Children

function Write-Line([string]$Text) {
    Write-Information -MessageData $Text -InformationAction Continue
}

function Wait-Until([string]$What, [scriptblock]$Condition, [int]$Seconds = 30) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    do {
        $value = & $Condition
        if ($value) {
            return $value
        }
        Start-Sleep -Milliseconds 250
    } while ((Get-Date) -lt $deadline)
    Save-Shot 'timeout'
    if ($script:window) {
        $ids = @($script:window.FindAll($descendants, [System.Windows.Automation.Condition]::TrueCondition) | ForEach-Object { '{0}={1}' -f $_.Current.AutomationId, $_.Current.Name } | Where-Object { $_ -ne '=' })
        Write-Line ('  on screen: ' + ($ids -join ' | '))
    }
    throw "Timed out after $Seconds s waiting for: $What"
}

function Find-Element([string]$Id, $Under = $script:window) {
    $condition = New-Object System.Windows.Automation.PropertyCondition($automation::AutomationIdProperty, $Id)
    $Under.FindFirst($descendants, $condition)
}

function Get-Element([string]$Id, $Under = $script:window) {
    Wait-Until "the control $Id" { Find-Element $Id $Under }
}

function Get-Text([string]$Id) {
    $element = Find-Element $Id
    if ($element) {
        $pattern = $null
        if ($element.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$pattern)) {
            return $pattern.Current.Value
        }
        return $element.Current.Name
    }
}

function Write-Text([string]$Id, [string]$Text) {
    (Get-Element $Id).GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).SetValue($Text)
}

function Invoke-Click([string]$Id, $Under = $script:window) {
    $canClick = New-Object System.Windows.Automation.AndCondition(
        (New-Object System.Windows.Automation.PropertyCondition($automation::AutomationIdProperty, $Id)),
        (New-Object System.Windows.Automation.PropertyCondition($automation::IsInvokePatternAvailableProperty, $true)))
    $button = Wait-Until "the button $Id" { $Under.FindFirst($descendants, $canClick) }
    [void](Wait-Until "$Id to be enabled" { $button.Current.IsEnabled })
    $button.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
}

function Select-Item($Element) {
    $Element.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select()
}

function Save-Shot([string]$Name, $Element = $script:window) {
    if (-not $Element) {
        return
    }
    Start-Sleep -Milliseconds 400
    $handle = [IntPtr]$Element.Current.NativeWindowHandle
    $edges = New-Object 'int[]' 4
    [void][SilentwrapTest.Native]::GetWindowRect($handle, $edges)
    $bitmap = New-Object System.Drawing.Bitmap(($edges[2] - $edges[0]), ($edges[3] - $edges[1]))
    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
    $target = $graphics.GetHdc()
    [void][SilentwrapTest.Native]::PrintWindow($handle, $target, 2)
    $graphics.ReleaseHdc($target)
    $graphics.Dispose()
    # Cut off the invisible border Windows draws around a window (attribute 9 is what a person sees).
    $visible = New-Object 'int[]' 4
    if ([SilentwrapTest.Native]::DwmGetWindowAttribute($handle, 9, $visible, 16) -eq 0) {
        $area = New-Object System.Drawing.Rectangle(($visible[0] - $edges[0]), ($visible[1] - $edges[1]), ($visible[2] - $visible[0]), ($visible[3] - $visible[1]))
        $cut = $bitmap.Clone($area, $bitmap.PixelFormat)
        $bitmap.Dispose()
        $bitmap = $cut
    }
    $bitmap.Save((Join-Path $shots "$Name.png"), [System.Drawing.Imaging.ImageFormat]::Png)
    $bitmap.Dispose()
    Write-Line "  screenshot: $Name.png"
}

function Send-Answer([ValidateSet('Yes', 'No')][string]$Answer, $Dialog) {
    # A message box has plain Windows buttons (6 is Yes, 7 is No), which get a click message (0xF5).
    $button = Get-Element (@{ Yes = '6'; No = '7' }[$Answer]) $Dialog
    [void][SilentwrapTest.Native]::PostMessage([IntPtr]$button.Current.NativeWindowHandle, 0xF5, [IntPtr]::Zero, [IntPtr]::Zero)
}

function Get-Dialog([string]$Title) {
    # A dialog the window owns is its child in the automation tree.
    $condition = New-Object System.Windows.Automation.AndCondition(
        (New-Object System.Windows.Automation.PropertyCondition($automation::ControlTypeProperty, [System.Windows.Automation.ControlType]::Window)),
        (New-Object System.Windows.Automation.PropertyCondition($automation::NameProperty, $Title)))
    $script:window.FindFirst($children, $condition)
}

function Assert-That([bool]$Condition, [string]$Message) {
    if (-not $Condition) {
        Save-Shot 'failed'
        throw "Failed: $Message"
    }
    Write-Line "  ok: $Message"
}

$packages = Join-Path $OutputPath 'packages'
$env:SILENTWRAP_HOME = Join-Path $OutputPath 'home'
New-Item -ItemType Directory -Path $env:SILENTWRAP_HOME, $packages -Force | Out-Null
& (Join-Path $PSScriptRoot 'Save-IntuneTool.ps1') -SilentwrapHome $env:SILENTWRAP_HOME
[System.IO.File]::WriteAllText((Join-Path $env:SILENTWRAP_HOME 'settings.json'), (@{ OutputPath = $packages; TestHost = 'Local' } | ConvertTo-Json))

$started = Get-Date
if ($ShortcutPath) {
    Write-Line "Opening $ShortcutPath"
    Start-Process -FilePath $ShortcutPath
}
else {
    Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -STA -File "{0}"' -f (Join-Path $root 'Silentwrap\Gui\Start-Window.ps1'))
}
$script:window = $null
# The hidden console has the shortcut's name too, so look for the WPF window.
$titleCondition = New-Object System.Windows.Automation.AndCondition(
    (New-Object System.Windows.Automation.PropertyCondition($automation::NameProperty, 'Silentwrap')),
    (New-Object System.Windows.Automation.PropertyCondition($automation::FrameworkIdProperty, 'WPF')))
$script:window = Wait-Until 'the Silentwrap window' { $automation::RootElement.FindFirst($children, $titleCondition) } 90
Write-Line ('The window opened in {0:N1} s.' -f ((Get-Date) - $started).TotalSeconds)
$processId = $script:window.Current.ProcessId

try {
    Write-Line 'Home'
    [void](Wait-Until 'the check of this PC' { $text = Get-Text 'SetupTitle'; $text -and $text -notlike 'Checking*' } 90)
    Write-Line ('  this PC: {0} {1}' -f (Get-Text 'SetupTitle'), (Get-Text 'SetupText'))
    Assert-That ((Get-Text 'SetupTitle') -notlike '*could not check*') 'the check of this PC gives an answer'
    $frame = $script:window.Current.BoundingRectangle
    $screen = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    Assert-That ($frame.Top -ge ($screen.Top - 8) -and $frame.Bottom -le ($screen.Bottom + 8)) ('the window fits a {0} x {1} screen' -f $screen.Width, $screen.Height)
    Save-Shot 'home'

    Write-Line 'App catalog'
    Invoke-Click 'HomeCatalogButton'
    [void](Get-Element 'CatalogGrid')
    Save-Shot 'catalog'
    Write-Text 'CatalogSearchBox' 'VLC'
    $rowCondition = New-Object System.Windows.Automation.PropertyCondition($automation::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataItem)
    $row = Wait-Until 'VLC in the list' { (Get-Element 'CatalogGrid').FindFirst($descendants, $rowCondition) }
    Select-Item $row
    Invoke-Click 'CatalogPackageButton'
    [void](Wait-Until 'the VLC download' { (Get-Text 'IdentifyStatusText') -like 'Done.*' } 300)
    Assert-That ([bool](Get-Text 'AppVersionBox')) ('VLC has a version: {0}' -f (Get-Text 'AppVersionBox'))
    Save-Shot 'package-details'

    Write-Line 'Package and test'
    Invoke-Click 'RunButton'
    $question = Wait-Until 'the question before testing on this machine' { Get-Dialog 'Silentwrap' }
    Send-Answer 'Yes' $question
    [void](Wait-Until 'the test step' { (Get-Text 'ProgressText') -like 'Testing*' -or (Find-Element 'ResultTitle') } 180)
    Assert-That (-not (Get-Element 'ProgressText').Current.IsOffscreen) 'the progress is in view'
    Save-Shot 'package-testing'
    [void](Wait-Until 'the result' { Get-Text 'ResultTitle' } 600)
    Write-Line ('  result: {0} / {1}' -f (Get-Text 'ResultTitle'), (Get-Text 'ResultDetail'))
    Assert-That (-not (Get-Element 'ResultTitle').Current.IsOffscreen) 'the result is in view'
    Save-Shot 'package-result'
    Assert-That ((Get-Text 'ResultTitle') -like 'Passed:*') 'VLC passes'

    Write-Line 'Add to Intune'
    Invoke-Click 'IntuneStepsButton'
    $intune = Wait-Until 'the Add to Intune window' { Get-Dialog 'Add to Intune - Silentwrap' }
    Save-Shot 'intune-steps' $intune
    $copyCondition = New-Object System.Windows.Automation.AndCondition(
        (New-Object System.Windows.Automation.PropertyCondition($automation::NameProperty, 'Copy')),
        (New-Object System.Windows.Automation.PropertyCondition($automation::IsInvokePatternAvailableProperty, $true)))
    $copy = $intune.FindFirst($descendants, $copyCondition)
    $copy.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    [void](Wait-Until 'the copied value' { [System.Windows.Forms.Clipboard]::GetText() -like '*VLC*' } 10)
    Assert-That $true 'Copy puts the app name on the clipboard'
    Invoke-Click 'IntuneCloseButton' $intune

    Write-Line 'The same app again'
    Invoke-Click 'RunButton'
    Send-Answer 'Yes' (Wait-Until 'the question before testing on this machine' { Get-Dialog 'Silentwrap' })
    $replace = Wait-Until 'the question about the existing package' {
        $dialog = Get-Dialog 'Silentwrap'
        if ($dialog) {
            $text = Find-Element '65535' $dialog
            if ($text -and $text.Current.Name -like '*already have a package*') { $dialog }
        }
    }
    Send-Answer 'No' $replace
    Write-Line '  ok: it asks before replacing a package'

    Write-Line 'My packages'
    Select-Item (Get-Element 'HistoryTab')
    [void](Wait-Until 'the package in the list' { (Get-Element 'HistoryGrid').FindFirst($descendants, $rowCondition) })
    Save-Shot 'my-packages'

    Write-Line 'An installer Silentwrap does not know'
    Select-Item (Get-Element 'PackageTab')
    Write-Text 'InstallerPathBox' (Join-Path $env:WINDIR 'System32\notepad.exe')
    Invoke-Click 'IdentifyButton'
    [void](Wait-Until 'the request for switches' { (Get-Text 'IdentifyStatusText') -like 'Needs your help*' } 60)
    Save-Shot 'unknown-installer'

    Write-Line 'Find apps to update'
    Select-Item (Get-Element 'HomeTab')
    Invoke-Click 'HomeScanButton'
    [void](Wait-Until 'the scan' { (Get-Text 'CatalogStatusText') -match 'are on this PC|scan failed' } 300)
    Assert-That ((Get-Text 'CatalogStatusText') -notlike '*scan failed*') (Get-Text 'CatalogStatusText')
    Save-Shot 'updates'

    Select-Item (Get-Element 'AITab')
    [void](Get-Element 'AIProviderCombo')
    Save-Shot 'ai-assist'

    $script:window.GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern).Close()
    [void](Wait-Until 'Silentwrap to close' { -not (Get-Process -Id $processId -ErrorAction SilentlyContinue) })
    Write-Line 'The window works.'
}
finally {
    # Only the Silentwrap this test started.
    Get-Process -Id $processId -ErrorAction SilentlyContinue | Stop-Process -Force
}
