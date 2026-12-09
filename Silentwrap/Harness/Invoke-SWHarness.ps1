<#
.SYNOPSIS
Silentwrap test harness: proves a PSADT package by installing and uninstalling it.

.DESCRIPTION
Runs inside Windows Sandbox (or on a disposable machine with the Local test
host). It does not need the Silentwrap module and runs in Windows PowerShell
5.1, which is all Windows Sandbox has.

Mode Test:
  1. Copies the package to a local work folder, as Intune does.
  2. Records the uninstall registry entries (HKLM 64-bit and 32-bit, HKCU).
  3. Runs Invoke-AppDeployToolkit.exe -DeploymentType Install -DeployMode Silent.
  4. Compares the uninstall entries. The new entry is the evidence for the
     detection rule. When no rule is given (EXE installers), one is made
     from that entry.
  5. Checks the detection rule finds the app.
  6. When CorrectUninstallName is set and the app registered under another
     name than expected, changes the uninstall name in the work copy.
  7. Runs the uninstall the same way and checks the rule no longer finds it.

Mode Uninstall runs only the uninstall and the final check. Test-SWPackage
uses it to clean up a disposable machine before a second test.

Progress goes to results\progress.json after each step. The result always
goes to results\result.json, even when a step fails, so the host never has
to wait for a time-out to learn what happened. It is written to a temporary
file first and then renamed, so the host never reads half a file.

.PARAMETER ConfigPath
The harness.json file written by Test-SWPackage.

.PARAMETER Mode
Test (default) or Uninstall.
#>
[CmdletBinding()]
param(
    [string]$ConfigPath,

    [ValidateSet('Test', 'Uninstall')]
    [string]$Mode = 'Test'
)

# Test-SWPackage copies the module's script-rename helpers next to the harness,
# so the uninstall name can be corrected in the same run. They are optional: the
# unit tests dot-source the harness from the module folder, where they are not.
foreach ($helper in @('ConvertTo-SWPSLiteral.ps1', 'ConvertTo-SWRenamedUninstall.ps1')) {
    $helperPath = Join-Path $PSScriptRoot $helper
    if ($PSScriptRoot -and (Test-Path -LiteralPath $helperPath -PathType Leaf)) {
        . $helperPath
    }
}

function Get-SWHarnessValue {
    # Reads a property that may not exist, without failing.
    param($InputObject, [string]$Name)
    if ($null -eq $InputObject) {
        return $null
    }
    # IDictionary covers both @{} and [ordered]@{}, which the rule is built as.
    if ($InputObject -is [System.Collections.IDictionary]) {
        return $InputObject[$Name]
    }
    $property = $InputObject.PSObject.Properties[$Name]
    if ($null -eq $property) {
        return $null
    }
    return $property.Value
}

function Get-SWUninstallEntry {
    # Reads every entry under the Uninstall keys that Add or Remove Programs uses.
    $locations = @(
        @{ Hive = 'HKLM'; View = '64'; Root = 'HKEY_LOCAL_MACHINE'; Path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall' }
        @{ Hive = 'HKLM'; View = '32'; Root = 'HKEY_LOCAL_MACHINE'; Path = 'SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall' }
        @{ Hive = 'HKCU'; View = 'User'; Root = 'HKEY_CURRENT_USER'; Path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall' }
    )
    foreach ($location in $locations) {
        $registryPath = 'Registry::{0}\{1}' -f $location.Root, $location.Path
        if (-not (Test-Path -LiteralPath $registryPath)) {
            continue
        }
        foreach ($key in @(Get-ChildItem -LiteralPath $registryPath -ErrorAction SilentlyContinue)) {
            $values = Get-ItemProperty -LiteralPath $key.PSPath -ErrorAction SilentlyContinue
            [pscustomobject]@{
                Id                   = '{0}|{1}|{2}' -f $location.Hive, $location.View, $key.PSChildName
                Hive                 = $location.Hive
                View                 = $location.View
                KeyName              = $key.PSChildName
                DisplayName          = Get-SWHarnessValue $values 'DisplayName'
                DisplayVersion       = Get-SWHarnessValue $values 'DisplayVersion'
                Publisher            = Get-SWHarnessValue $values 'Publisher'
                UninstallString      = Get-SWHarnessValue $values 'UninstallString'
                QuietUninstallString = Get-SWHarnessValue $values 'QuietUninstallString'
                WindowsInstaller     = Get-SWHarnessValue $values 'WindowsInstaller'
                SystemComponent      = Get-SWHarnessValue $values 'SystemComponent'
            }
        }
    }
}

function Compare-SWUninstallSnapshot {
    # Returns the entries in After that were not in Before.
    param([object[]]$Before = @(), [object[]]$After = @())
    $known = @{}
    foreach ($entry in $Before) {
        $known[$entry.Id] = $true
    }
    return @($After | Where-Object { -not $known.ContainsKey($_.Id) })
}

function Select-SWObservedApp {
    <#
    Picks the uninstall entry that the install created for the app itself.
    Hidden entries (SystemComponent = 1, such as the MSIs inside a bundle)
    and entries without a name are skipped. When several are left, the one
    whose name matches the expected name wins.
    #>
    param([object[]]$Added = @(), [string]$ExpectedName)

    $visible = @($Added | Where-Object { $_.DisplayName -and [string]$_.SystemComponent -ne '1' })
    $machine = @($visible | Where-Object { $_.Hive -eq 'HKLM' })
    $result = @{ Entry = $null; Reason = $null; Candidates = @($visible | ForEach-Object { $_.DisplayName }) }

    if ($machine.Count -eq 0) {
        if ($visible.Count -gt 0) {
            $result.Reason = 'The app registered itself for the current user only (HKCU), so it is a per-user install. Intune installs in the system context.'
        }
        else {
            $result.Reason = 'The install added no visible entry to Add or Remove Programs.'
        }
        return $result
    }
    if ($machine.Count -eq 1) {
        $result.Entry = $machine[0]
        return $result
    }
    if ($ExpectedName) {
        foreach ($test in @(
                { param($n) $n -eq $ExpectedName },
                { param($n) $n.StartsWith($ExpectedName, [System.StringComparison]::OrdinalIgnoreCase) },
                { param($n) $n.IndexOf($ExpectedName, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 }
            )) {
            $found = @($machine | Where-Object { & $test $_.DisplayName })
            if ($found.Count -eq 1) {
                $result.Entry = $found[0]
                return $result
            }
        }
    }
    $result.Reason = 'The install added several entries to Add or Remove Programs and none matches the expected name: {0}.' -f (($machine | ForEach-Object { $_.DisplayName }) -join '; ')
    return $result
}

function ConvertTo-SWVersion {
    # Turns '8.9.1' or '26.06' into a [version]; returns $null for anything else.
    param([string]$Text)
    if (-not $Text) {
        return $null
    }
    $trimmed = $Text.Trim()
    if ($trimmed -notmatch '^\d+(\.\d+){0,3}$') {
        return $null
    }
    if ($trimmed -notmatch '\.') {
        $trimmed += '.0'
    }
    return [version]$trimmed
}

function ConvertTo-SWDetectionRule {
    # Makes an Intune-style registry detection rule from an uninstall entry.
    param([Parameter(Mandatory)]$Entry)
    $rule = [ordered]@{
        Type                 = 'Registry'
        Hive                 = 'HKEY_LOCAL_MACHINE'
        KeyPath              = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\' + $Entry.KeyName
        Check32BitOn64System = ($Entry.View -eq '32')
        ValueName            = $null
        Operator             = 'Exists'
        Value                = $null
    }
    if (ConvertTo-SWVersion $Entry.DisplayVersion) {
        $rule.ValueName = 'DisplayVersion'
        $rule.Operator = 'VersionGreaterThanOrEqual'
        $rule.Value = ([string]$Entry.DisplayVersion).Trim()
    }
    return $rule
}

function Test-SWDetectionRule {
    # Checks a detection rule against an uninstall snapshot. Returns $true when the app is found.
    param([Parameter(Mandatory)]$Rule, [object[]]$Snapshot = @())

    $type = Get-SWHarnessValue $Rule 'Type'
    if ($type -eq 'MsiProductCode') {
        $code = [string](Get-SWHarnessValue $Rule 'ProductCode')
        return [bool](@($Snapshot | Where-Object { $_.Hive -eq 'HKLM' -and $_.KeyName -eq $code }).Count)
    }
    if ($type -eq 'Registry') {
        $keyName = ([string](Get-SWHarnessValue $Rule 'KeyPath')).Split('\')[-1]
        $view = '64'
        if (Get-SWHarnessValue $Rule 'Check32BitOn64System') {
            $view = '32'
        }
        $entries = @($Snapshot | Where-Object { $_.Hive -eq 'HKLM' -and $_.View -eq $view -and $_.KeyName -eq $keyName })
        if ($entries.Count -eq 0) {
            return $false
        }
        if ((Get-SWHarnessValue $Rule 'Operator') -eq 'VersionGreaterThanOrEqual') {
            $wanted = ConvertTo-SWVersion (Get-SWHarnessValue $Rule 'Value')
            $actual = ConvertTo-SWVersion $entries[0].DisplayVersion
            return ($null -ne $wanted -and $null -ne $actual -and $actual -ge $wanted)
        }
        return $true
    }
    throw "Unknown detection rule type '$type'."
}

function Get-SWExitOutcome {
    # Maps an exit code to the result Intune would report with its default return codes.
    param([AllowNull()]$ExitCode, [bool]$TimedOut)
    if ($TimedOut) {
        return 'TimedOut'
    }
    switch ([string]$ExitCode) {
        '0' { return 'Success' }
        '1707' { return 'Success' }
        '3010' { return 'SuccessRebootRequired' }
        '1641' { return 'SuccessRebootRequired' }
        '1618' { return 'Retry' }
        default { return 'Failed' }
    }
}

function Invoke-SWDeployment {
    # Runs Invoke-AppDeployToolkit.exe silently and waits for it, with a time limit.
    param(
        [Parameter(Mandatory)][string]$PackagePath,
        [Parameter(Mandatory)][ValidateSet('Install', 'Uninstall')][string]$DeploymentType,
        [Parameter(Mandatory)][int]$TimeoutSeconds
    )

    $started = Get-Date
    $process = Start-Process -FilePath (Join-Path $PackagePath 'Invoke-AppDeployToolkit.exe') `
        -ArgumentList @('-DeploymentType', $DeploymentType, '-DeployMode', 'Silent') `
        -WorkingDirectory $PackagePath -PassThru -WindowStyle Hidden
    # Reading Handle makes ExitCode available after the process ends in Windows PowerShell 5.1.
    $null = $process.Handle
    $timedOut = -not $process.WaitForExit($TimeoutSeconds * 1000)
    $exitCode = $null
    if ($timedOut) {
        & taskkill.exe /PID $process.Id /T /F | Out-Null
    }
    else {
        $exitCode = $process.ExitCode
    }

    return [ordered]@{
        DeploymentType  = $DeploymentType
        Command         = "Invoke-AppDeployToolkit.exe -DeploymentType $DeploymentType -DeployMode Silent"
        ExitCode        = $exitCode
        Outcome         = Get-SWExitOutcome -ExitCode $exitCode -TimedOut $timedOut
        TimedOut        = $timedOut
        DurationSeconds = [math]::Round(((Get-Date) - $started).TotalSeconds, 1)
    }
}

function Invoke-SWUninstallNameCorrection {
    <#
    Changes the uninstall name in the work copy of Invoke-AppDeployToolkit.ps1,
    so the uninstall in this run uses the name the app really registered under.
    Returns what changed and the SHA256 of the corrected script; the host makes
    the same change to the package and compares the hash, so the package it
    builds is the one that ran. Never throws: a problem is returned as Error,
    and the host then corrects the package and runs the whole test again.
    #>
    param([Parameter(Mandatory)][string]$WorkPath, [string]$From, [Parameter(Mandatory)][string]$DisplayName)

    $correction = [ordered]@{ From = $From; To = $DisplayName; ScriptSha256 = $null; Error = $null }
    try {
        if (-not (Get-Command -Name 'ConvertTo-SWRenamedUninstall' -ErrorAction SilentlyContinue)) {
            throw 'The rename helper was not copied next to the harness.'
        }
        $scriptPath = Join-Path $WorkPath 'Invoke-AppDeployToolkit.ps1'
        $text = ConvertTo-SWRenamedUninstall -ScriptText ([System.IO.File]::ReadAllText($scriptPath)) -DisplayName $DisplayName
        # Same encoding as Test-SWPackage, so the hashes match.
        [System.IO.File]::WriteAllText($scriptPath, $text, (New-Object System.Text.UTF8Encoding $true))
        $correction.ScriptSha256 = (Get-FileHash -LiteralPath $scriptPath -Algorithm SHA256).Hash
    }
    catch {
        $correction.Error = $_.Exception.Message
    }
    return $correction
}

function Write-SWHarnessJson {
    # Writes JSON to a temporary file and renames it, so readers never see half a file.
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$InputObject)
    $temporary = $Path + '.tmp'
    [System.IO.File]::WriteAllText($temporary, ($InputObject | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding $false))
    Move-Item -LiteralPath $temporary -Destination $Path -Force
}

function Invoke-SWHarness {
    param([Parameter(Mandatory)][string]$ConfigPath, [string]$Mode = 'Test')

    $config = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json
    $resultsPath = [string]$config.ResultsPath
    New-Item -ItemType Directory -Path $resultsPath -Force | Out-Null
    $progressPath = Join-Path $resultsPath 'progress.json'
    $harnessStarted = Get-Date

    $result = [ordered]@{
        SchemaVersion           = 1
        Mode                    = $Mode
        ComputerName            = $env:COMPUTERNAME
        OSVersion               = [System.Environment]::OSVersion.VersionString
        PowerShellVersion       = $PSVersionTable.PSVersion.ToString()
        IsElevated              = $false
        StartedAt               = $harnessStarted.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        FinishedAt              = $null
        Install                 = $null
        Uninstall               = $null
        DetectionRule           = Get-SWHarnessValue $config 'DetectionRule'
        DetectionRuleSource     = 'Given'
        DetectedBeforeInstall   = $null
        DetectedAfterInstall    = $null
        DetectedAfterUninstall  = $null
        ObservedApp             = $null
        UninstallNameCorrection = $null
        AddedEntries            = @()
        Leftovers               = @()
        Logs                    = @()
        Passed                  = $false
        Failures                = @()
    }
    $failures = New-Object System.Collections.Generic.List[string]

    function Write-SWProgress([string]$Step, [string]$Message) {
        Write-SWHarnessJson -Path $progressPath -InputObject ([ordered]@{ Step = $Step; Message = $Message; Time = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') })
    }

    try {
        $identity = [System.Security.Principal.WindowsPrincipal][System.Security.Principal.WindowsIdentity]::GetCurrent()
        $result.IsElevated = $identity.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
        if (-not $result.IsElevated) {
            throw 'The harness is not running as an administrator, so PSADT cannot install for the device.'
        }

        Write-SWProgress 'Prepare' 'Copying the package to a local folder.'
        $workPath = [string]$config.WorkPath
        if (Test-Path -LiteralPath $workPath) {
            Remove-Item -LiteralPath $workPath -Recurse -Force
        }
        New-Item -ItemType Directory -Path $workPath -Force | Out-Null
        Copy-Item -Path (Join-Path ([string]$config.PackagePath) '*') -Destination $workPath -Recurse -Force

        $rule = $result.DetectionRule

        if ($Mode -eq 'Test') {
            Write-SWProgress 'Install' 'Recording uninstall entries, then installing.'
            $before = @(Get-SWUninstallEntry)
            if ($rule) {
                $result.DetectedBeforeInstall = Test-SWDetectionRule -Rule $rule -Snapshot $before
                if ($result.DetectedBeforeInstall) {
                    throw 'The app was already installed before the test, so the test would prove nothing.'
                }
            }

            $result.Install = Invoke-SWDeployment -PackagePath $workPath -DeploymentType Install -TimeoutSeconds ([int]$config.InstallTimeoutSeconds)
            $afterInstall = @(Get-SWUninstallEntry)
            $added = Compare-SWUninstallSnapshot -Before $before -After $afterInstall
            $result.AddedEntries = $added

            $observed = Select-SWObservedApp -Added $added -ExpectedName ([string]$config.ExpectedDisplayName)
            if ($observed.Entry) {
                $result.ObservedApp = $observed.Entry
                # The app registered under another name than the script uninstalls. Correct
                # the work copy now, so this run proves the corrected uninstall.
                $expectedName = [string]$config.ExpectedDisplayName
                $observedName = [string]$observed.Entry.DisplayName
                if ((Get-SWHarnessValue $config 'CorrectUninstallName') -eq $true -and $expectedName -and $observedName -and $observedName -ne $expectedName) {
                    Write-SWProgress 'Correct' ("The app registered as '{0}', not '{1}'. Correcting the uninstall step." -f $observedName, $expectedName)
                    $result.UninstallNameCorrection = Invoke-SWUninstallNameCorrection -WorkPath $workPath -From $expectedName -DisplayName $observedName
                }
            }
            if ($result.Install.Outcome -notin @('Success', 'SuccessRebootRequired')) {
                $failures.Add(('Install ended with exit code {0} ({1}).' -f $result.Install.ExitCode, $result.Install.Outcome))
            }

            if (-not $rule) {
                if ($observed.Entry) {
                    $rule = ConvertTo-SWDetectionRule -Entry $observed.Entry
                    $result.DetectionRule = $rule
                    $result.DetectionRuleSource = 'Observed'
                }
                else {
                    $failures.Add('No detection rule could be made: ' + $observed.Reason)
                }
            }
            if ($rule) {
                Write-SWProgress 'Detect' 'Checking the detection rule after install.'
                $result.DetectedAfterInstall = Test-SWDetectionRule -Rule $rule -Snapshot $afterInstall
                if (-not $result.DetectedAfterInstall) {
                    $failures.Add('The detection rule does not find the app after install.')
                }
            }
        }

        Write-SWProgress 'Uninstall' 'Uninstalling.'
        $result.Uninstall = Invoke-SWDeployment -PackagePath $workPath -DeploymentType Uninstall -TimeoutSeconds ([int]$config.UninstallTimeoutSeconds)
        $afterUninstall = @(Get-SWUninstallEntry)
        if ($result.Uninstall.Outcome -notin @('Success', 'SuccessRebootRequired')) {
            $failures.Add(('Uninstall ended with exit code {0} ({1}).' -f $result.Uninstall.ExitCode, $result.Uninstall.Outcome))
        }
        if ($rule) {
            Write-SWProgress 'Detect' 'Checking the detection rule after uninstall.'
            $result.DetectedAfterUninstall = Test-SWDetectionRule -Rule $rule -Snapshot $afterUninstall
            if ($result.DetectedAfterUninstall) {
                $failures.Add('The detection rule still finds the app after uninstall.')
            }
        }
        if ($Mode -eq 'Test') {
            # Entries the install added that are still there after uninstall.
            $result.Leftovers = @(Compare-SWUninstallSnapshot -Before $before -After $afterUninstall)
        }
    }
    catch {
        $failures.Add('The harness stopped: ' + $_.Exception.Message)
    }
    finally {
        # Keep the PSADT and MSI logs written during the test.
        try {
            $logFolder = Join-Path $env:WINDIR 'Logs\Software'
            if (Test-Path -LiteralPath $logFolder) {
                $logTarget = Join-Path $resultsPath 'logs'
                New-Item -ItemType Directory -Path $logTarget -Force | Out-Null
                foreach ($log in @(Get-ChildItem -LiteralPath $logFolder -File -Recurse | Where-Object { $_.LastWriteTime -ge $harnessStarted.AddSeconds(-5) })) {
                    Copy-Item -LiteralPath $log.FullName -Destination (Join-Path $logTarget $log.Name) -Force
                    $result.Logs += $log.Name
                }
            }
        }
        catch {
            $failures.Add('Could not copy the logs: ' + $_.Exception.Message)
        }

        # The work folder is only a copy of the package; the results and logs are kept.
        if ($config.WorkPath -and (Test-Path -LiteralPath ([string]$config.WorkPath))) {
            Remove-Item -LiteralPath ([string]$config.WorkPath) -Recurse -Force -ErrorAction SilentlyContinue
        }

        $result.Failures = $failures.ToArray()
        $result.Passed = ($failures.Count -eq 0)
        $result.FinishedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        Write-SWProgress 'Done' ('Finished. Passed: {0}.' -f $result.Passed)
        Write-SWHarnessJson -Path (Join-Path $resultsPath 'result.json') -InputObject $result
    }
}

# Run only when started as a script, not when dot-sourced by the unit tests.
if ($MyInvocation.InvocationName -ne '.' -and $ConfigPath) {
    Invoke-SWHarness -ConfigPath $ConfigPath -Mode $Mode
}
