# Opens the Silentwrap window. The Start menu shortcut and
# Start-Silentwrap.cmd both run this file.
#
# The console is hidden when the shortcut starts it, so an error that stops
# Silentwrap from opening is shown in a message box.
param(
    [string]$Path
)

try {
    Import-Module -Name (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'Silentwrap.psd1') -ErrorAction Stop
    $parameters = @{ ErrorAction = 'Stop' }
    if ($Path) {
        $parameters.Path = $Path
    }
    Show-Silentwrap @parameters
}
catch {
    Add-Type -AssemblyName System.Windows.Forms
    $newLine = [Environment]::NewLine
    $text = 'Silentwrap could not open.' + $newLine + $newLine + $_.Exception.Message + $newLine + $newLine + 'If this keeps happening, please report it: https://github.com/mfadzli-cmd/Silentwrap/issues'
    [void][System.Windows.Forms.MessageBox]::Show($text, 'Silentwrap', 'OK', 'Error')
    exit 1
}
