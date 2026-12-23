function ConvertTo-SWSetupSummary {
    <#
    .SYNOPSIS
    Turns the checks of Test-SWPrerequisite into one plain answer: can this PC run the test?

    .DESCRIPTION
    Returns State, Title, Text and CanTurnOnSandbox. State is:

    - Ready: a test can start.
    - Action: one thing to do first, such as turning on Windows Sandbox.
    - Blocked: this PC can't run Windows Sandbox (its Windows edition).
    - Unknown: the checks gave no result.

    .PARAMETER Check
    The results of Test-SWPrerequisite.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()]
        [AllowNull()]
        [object[]]$Check
    )

    $new = {
        param([string]$State, [string]$Title, [string]$Text, [bool]$CanTurnOnSandbox)
        [pscustomobject]@{ State = $State; Title = $Title; Text = $Text; CanTurnOnSandbox = $CanTurnOnSandbox }
    }
    $byName = @{}
    foreach ($item in @($Check | Where-Object { $_ })) {
        $byName[[string]$item.Check] = $item
    }
    if ($byName.Count -eq 0) {
        return & $new 'Unknown' 'Silentwrap could not check this PC' 'You can still try to package an app. If the test does not start, Silentwrap says what is missing.' $false
    }

    foreach ($name in @('Windows', 'Windows edition')) {
        if ($byName.ContainsKey($name) -and $byName[$name].Status -eq 'Fail') {
            return & $new 'Blocked' 'This PC cannot run the test' ('{0} {1}' -f $byName[$name].Detail, $byName[$name].Fix) $false
        }
    }
    if ($byName.ContainsKey('Virtualization') -and $byName['Virtualization'].Status -eq 'Fail') {
        return & $new 'Action' 'One thing to do first: turn on virtualization' ('Windows Sandbox needs it. {0}' -f $byName['Virtualization'].Fix) $false
    }
    if ($byName.ContainsKey('Windows Sandbox') -and $byName['Windows Sandbox'].Status -eq 'Fail') {
        return & $new 'Action' 'One thing to do first: turn on Windows Sandbox' 'It is a free part of Windows, and Silentwrap tests every app in it. Windows asks for administrator permission once, and the PC needs a restart.' $true
    }
    if ($byName.ContainsKey('Running Sandbox') -and $byName['Running Sandbox'].Status -eq 'Warning') {
        return & $new 'Action' 'Close Windows Sandbox before you start a test' 'It is open now, and Windows allows only one at a time.' $false
    }
    $network = @($byName.Keys | Where-Object { $_ -like 'Network:*' -and $byName[$_].Status -ne 'Pass' } | Sort-Object)
    if ($network.Count -gt 0) {
        $sites = ($network | ForEach-Object { $_.Substring(8).Trim() }) -join ' and '
        return & $new 'Action' ('This PC cannot reach {0}' -f $sites) 'Silentwrap downloads two free packaging tools the first time you use it. Check the internet connection, or ask whoever manages your proxy or firewall to allow it.' $false
    }
    return & $new 'Ready' 'This PC is ready' 'Windows Sandbox is turned on, so you can package and test an app now.' $false
}
