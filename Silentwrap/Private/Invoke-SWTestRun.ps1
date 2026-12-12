function ConvertTo-SWSandboxXml {
    <#
    .SYNOPSIS
    Writes the Windows Sandbox configuration (.wsb) for one test run.

    .DESCRIPTION
    Maps three host folders into the Sandbox: the package and the harness
    read-only, and the results folder writable. Networking, the virtual GPU,
    clipboard and printer redirection, and audio and video input are off.
    The logon command starts the harness.

    .PARAMETER PackagePath
    The PSADT package folder on the host.

    .PARAMETER HarnessPath
    The folder with Invoke-SWHarness.ps1 and harness.json on the host.

    .PARAMETER ResultsPath
    The folder the harness writes results to, on the host.

    .PARAMETER Mode
    The harness mode, Test or Uninstall.

    .PARAMETER AllowNetwork
    Turns networking on, for installers that download during install.

    .PARAMETER MemoryInMB
    Memory for the Sandbox.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$PackagePath,

        [Parameter(Mandatory)]
        [string]$HarnessPath,

        [Parameter(Mandatory)]
        [string]$ResultsPath,

        [ValidateSet('Test', 'Uninstall')]
        [string]$Mode = 'Test',

        [switch]$AllowNetwork,

        [ValidateRange(2048, 65536)]
        [int]$MemoryInMB = 4096
    )

    $document = New-Object -TypeName System.Xml.XmlDocument
    $configuration = $document.AppendChild($document.CreateElement('Configuration'))

    $settings = [ordered]@{
        VGpu                 = 'Disable'
        Networking           = 'Disable'
        AudioInput           = 'Disable'
        VideoInput           = 'Disable'
        ClipboardRedirection = 'Disable'
        PrinterRedirection   = 'Disable'
        MemoryInMB           = [string]$MemoryInMB
    }
    if ($AllowNetwork) {
        $settings.Networking = 'Enable'
    }
    foreach ($name in $settings.Keys) {
        $element = $configuration.AppendChild($document.CreateElement($name))
        $element.InnerText = $settings[$name]
    }

    $mappedFolders = $configuration.AppendChild($document.CreateElement('MappedFolders'))
    foreach ($folder in @(
            @{ Host = $PackagePath; Sandbox = 'C:\Silentwrap\Package'; ReadOnly = 'true' }
            @{ Host = $HarnessPath; Sandbox = 'C:\Silentwrap\Harness'; ReadOnly = 'true' }
            @{ Host = $ResultsPath; Sandbox = 'C:\Silentwrap\Results'; ReadOnly = 'false' }
        )) {
        $mapped = $mappedFolders.AppendChild($document.CreateElement('MappedFolder'))
        $mapped.AppendChild($document.CreateElement('HostFolder')).InnerText = $folder.Host
        $mapped.AppendChild($document.CreateElement('SandboxFolder')).InnerText = $folder.Sandbox
        $mapped.AppendChild($document.CreateElement('ReadOnly')).InnerText = $folder.ReadOnly
    }

    $logon = $configuration.AppendChild($document.CreateElement('LogonCommand'))
    $logon.AppendChild($document.CreateElement('Command')).InnerText = (
        'powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File C:\Silentwrap\Harness\Invoke-SWHarness.ps1 -ConfigPath C:\Silentwrap\Harness\harness.json -Mode {0}' -f $Mode
    )

    $writer = New-Object -TypeName System.IO.StringWriter
    $xmlSettings = New-Object -TypeName System.Xml.XmlWriterSettings
    $xmlSettings.Indent = $true
    $xmlSettings.OmitXmlDeclaration = $true
    $xmlWriter = [System.Xml.XmlWriter]::Create($writer, $xmlSettings)
    try {
        $document.Save($xmlWriter)
    }
    finally {
        $xmlWriter.Dispose()
    }
    return $writer.ToString()
}

function Get-SWSandboxProcess {
    <#
    .SYNOPSIS
    Returns the running Windows Sandbox processes.
    #>
    [CmdletBinding()]
    [OutputType([System.Diagnostics.Process])]
    param()

    return @(Get-Process -Name 'WindowsSandbox', 'WindowsSandboxClient', 'WindowsSandboxRemoteSession' -ErrorAction SilentlyContinue)
}

function Start-SWSandboxProcess {
    <#
    .SYNOPSIS
    Opens a .wsb file in Windows Sandbox.

    .PARAMETER WsbPath
    The .wsb file.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [string]$WsbPath
    )

    $executable = Join-Path -Path $env:WINDIR -ChildPath 'System32\WindowsSandbox.exe'
    if (-not $PSCmdlet.ShouldProcess($WsbPath, 'Start Windows Sandbox')) {
        return
    }
    if (Test-Path -LiteralPath $executable -PathType Leaf) {
        Start-Process -FilePath $executable -ArgumentList ('"{0}"' -f $WsbPath) | Out-Null
    }
    else {
        # Newer Windows builds ship Windows Sandbox as an app that opens .wsb files.
        Start-Process -FilePath $WsbPath | Out-Null
    }
}

function Stop-SWSandboxProcess {
    <#
    .SYNOPSIS
    Closes Windows Sandbox.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param()

    foreach ($process in Get-SWSandboxProcess) {
        if ($PSCmdlet.ShouldProcess($process.Name, 'Close Windows Sandbox')) {
            Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
        }
    }
}

function Test-SWSandboxAvailable {
    <#
    .SYNOPSIS
    Returns $null when Windows Sandbox can be used, or the reason it cannot.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $executable = Join-Path -Path $env:WINDIR -ChildPath 'System32\WindowsSandbox.exe'
    $cli = Get-Command -Name 'wsb.exe' -ErrorAction SilentlyContinue
    if (-not (Test-Path -LiteralPath $executable -PathType Leaf) -and -not $cli) {
        return 'Windows Sandbox is not turned on. Turn on the "Windows Sandbox" optional feature (Windows 10 or 11 Pro, Enterprise or Education) and restart. Run Test-SWPrerequisite to check everything Silentwrap needs.'
    }
    if (@(Get-SWSandboxProcess).Count -gt 0) {
        return 'Windows Sandbox is already running, and Windows allows only one at a time. Close it and try again.'
    }
    return $null
}

function Wait-SWTestResult {
    <#
    .SYNOPSIS
    Waits until the harness writes result.json, the time limit passes, or the test host stops.

    .PARAMETER ResultsPath
    The results folder on the host.

    .PARAMETER TimeoutSeconds
    How long to wait.

    .PARAMETER IsRunning
    A script block that returns $false once the test host has stopped.

    .PARAMETER PollSeconds
    How often to look.

    .PARAMETER Activity
    The title of the progress bar.

    .OUTPUTS
    Finished, TimedOut or Stopped.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$ResultsPath,

        [Parameter(Mandatory)]
        [int]$TimeoutSeconds,

        [Parameter(Mandatory)]
        [scriptblock]$IsRunning,

        [ValidateRange(0, 60)]
        [double]$PollSeconds = 2,

        [string]$Activity = 'Testing the package'
    )

    $resultPath = Join-Path -Path $ResultsPath -ChildPath 'result.json'
    $progressPath = Join-Path -Path $ResultsPath -ChildPath 'progress.json'
    $startedAt = Get-Date
    $deadline = $startedAt.AddSeconds($TimeoutSeconds)
    $lastStep = $null
    $status = 'Starting the test host.'

    try {
        while ($true) {
            if (Test-Path -LiteralPath $resultPath -PathType Leaf) {
                return 'Finished'
            }
            if (Test-Path -LiteralPath $progressPath -PathType Leaf) {
                try {
                    $progress = Get-Content -LiteralPath $progressPath -Raw | ConvertFrom-Json
                    if ($progress.Step -ne $lastStep) {
                        $lastStep = $progress.Step
                        $status = '{0}: {1}' -f $progress.Step, $progress.Message
                        Write-Verbose "Test step: $($progress.Step). $($progress.Message)"
                    }
                }
                catch {
                    Write-Verbose 'progress.json is being written; trying again.'
                }
            }
            $elapsed = (Get-Date) - $startedAt
            Write-Progress -Activity $Activity -Status $status -CurrentOperation ('{0:00}:{1:00} elapsed' -f [math]::Floor($elapsed.TotalMinutes), $elapsed.Seconds)
            if ((Get-Date) -ge $deadline) {
                return 'TimedOut'
            }
            if (-not (& $IsRunning)) {
                # The host stopped; give the file system a moment, then look once more.
                Start-Sleep -Seconds 1
                if (Test-Path -LiteralPath $resultPath -PathType Leaf) {
                    return 'Finished'
                }
                return 'Stopped'
            }
            Start-Sleep -Milliseconds ([int]($PollSeconds * 1000))
        }
    }
    finally {
        Write-Progress -Activity $Activity -Completed
    }
}

function Invoke-SWTestRun {
    <#
    .SYNOPSIS
    Runs the harness once for a package, in Windows Sandbox or on this machine.

    .DESCRIPTION
    Creates <package root>\Tests\<run id>\ with the harness, its config and
    the results, starts the test host, waits for result.json and returns it.
    When the harness never writes a result, a failed result is returned that
    says why (time-out, or the host stopped early).

    .PARAMETER Root
    The package root folder (the one with silentwrap.json).

    .PARAMETER Mode
    Test or Uninstall.

    .PARAMETER DetectionRule
    The rule to check. When $null, the harness makes one from the observed uninstall entry.

    .PARAMETER ExpectedDisplayName
    The name the app is expected to register under.

    .PARAMETER CorrectUninstallName
    When the app registers under another name than ExpectedDisplayName, the
    harness corrects the uninstall name in its copy of the package before it
    uninstalls, and reports the change in UninstallNameCorrection.

    .PARAMETER TestHost
    Sandbox or Local.

    .PARAMETER TimeoutMinutes
    The time limit for each of install and uninstall.

    .PARAMETER AllowNetwork
    Turns on networking in the Sandbox.

    .PARAMETER MemoryInMB
    Memory for the Sandbox.

    .PARAMETER PollSeconds
    How often to look for the result.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string]$Root,

        [ValidateSet('Test', 'Uninstall')]
        [string]$Mode = 'Test',

        [AllowNull()]
        [object]$DetectionRule,

        [string]$ExpectedDisplayName,

        [switch]$CorrectUninstallName,

        [Parameter(Mandatory)]
        [ValidateSet('Sandbox', 'Local')]
        [string]$TestHost,

        [int]$TimeoutMinutes = 30,

        [switch]$AllowNetwork,

        [int]$MemoryInMB = 4096,

        [double]$PollSeconds = 2
    )

    $runId = '{0}-{1}' -f (Get-Date).ToString('yyyyMMdd-HHmmss'), $Mode.ToLowerInvariant()
    $runPath = Join-Path -Path $Root -ChildPath ('Tests/' + $runId)
    $suffix = 1
    while (Test-Path -LiteralPath $runPath) {
        $suffix++
        $runPath = Join-Path -Path $Root -ChildPath ('Tests/{0}-{1}' -f $runId, $suffix)
    }
    $harnessPath = Join-Path -Path $runPath -ChildPath 'harness'
    $resultsPath = Join-Path -Path $runPath -ChildPath 'results'
    New-Item -ItemType Directory -Path $harnessPath, $resultsPath -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path -Path $script:SWModuleRoot -ChildPath 'Harness/Invoke-SWHarness.ps1') -Destination $harnessPath
    # The harness uses the module's own rename code to correct the uninstall name.
    foreach ($helper in @('ConvertTo-SWPSLiteral.ps1', 'ConvertTo-SWRenamedUninstall.ps1')) {
        Copy-Item -LiteralPath (Join-Path -Path $script:SWModuleRoot -ChildPath ('Private/' + $helper)) -Destination $harnessPath
    }

    $packagePath = Join-Path -Path $Root -ChildPath 'Package'
    $stepSeconds = $TimeoutMinutes * 60
    $config = [ordered]@{
        PackagePath             = $packagePath
        ResultsPath             = $resultsPath
        WorkPath                = Join-Path -Path $runPath -ChildPath 'work'
        DetectionRule           = $DetectionRule
        ExpectedDisplayName     = $ExpectedDisplayName
        CorrectUninstallName    = [bool]$CorrectUninstallName
        InstallTimeoutSeconds   = $stepSeconds
        UninstallTimeoutSeconds = $stepSeconds
    }
    if ($TestHost -eq 'Sandbox') {
        $config.PackagePath = 'C:\Silentwrap\Package'
        $config.ResultsPath = 'C:\Silentwrap\Results'
        $config.WorkPath = 'C:\SilentwrapRun\Package'
    }
    $configPath = Join-Path -Path $harnessPath -ChildPath 'harness.json'
    [System.IO.File]::WriteAllText($configPath, ($config | ConvertTo-Json -Depth 6), (New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false))

    # Install and uninstall each get the step limit; Sandbox start-up gets five minutes more.
    $waitSeconds = (2 * $stepSeconds) + 300
    Write-Verbose "Running the $Mode test in $TestHost. Results: $resultsPath"
    $activity = 'Silentwrap: testing in Windows Sandbox'
    if ($TestHost -eq 'Local') {
        $activity = 'Silentwrap: testing on this machine'
    }

    if ($TestHost -eq 'Sandbox') {
        $wsbPath = Join-Path -Path $runPath -ChildPath 'silentwrap.wsb'
        $xml = ConvertTo-SWSandboxXml -PackagePath $packagePath -HarnessPath $harnessPath -ResultsPath $resultsPath -Mode $Mode -AllowNetwork:$AllowNetwork -MemoryInMB $MemoryInMB
        [System.IO.File]::WriteAllText($wsbPath, $xml, (New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false))

        Start-SWSandboxProcess -WsbPath $wsbPath
        try {
            # Windows Sandbox takes a moment to appear; count it as running until then.
            $startedAt = Get-Date
            $isRunning = { ((Get-Date) - $startedAt).TotalSeconds -lt 90 -or @(Get-SWSandboxProcess).Count -gt 0 }
            $state = Wait-SWTestResult -ResultsPath $resultsPath -TimeoutSeconds $waitSeconds -IsRunning $isRunning -PollSeconds $PollSeconds -Activity $activity
        }
        finally {
            Stop-SWSandboxProcess
        }
    }
    else {
        $powershell = Join-Path -Path $env:SystemRoot -ChildPath 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f (Join-Path $harnessPath 'Invoke-SWHarness.ps1')), '-ConfigPath', ('"{0}"' -f $configPath), '-Mode', $Mode)
        $process = Start-Process -FilePath $powershell -ArgumentList $arguments -PassThru -WindowStyle Hidden
        $isRunning = { -not $process.HasExited }
        try {
            $state = Wait-SWTestResult -ResultsPath $resultsPath -TimeoutSeconds $waitSeconds -IsRunning $isRunning -PollSeconds $PollSeconds -Activity $activity
        }
        finally {
            # Also when the run is stopped (Ctrl+C, or Cancel in the window).
            if (-not $process.HasExited) {
                & taskkill.exe /PID $process.Id /T /F | Out-Null
            }
        }
    }

    $resultPath = Join-Path -Path $resultsPath -ChildPath 'result.json'
    if ($state -eq 'Finished') {
        $result = Get-Content -LiteralPath $resultPath -Raw | ConvertFrom-Json
    }
    else {
        $reason = 'The test did not finish within {0} minutes.' -f [math]::Round($waitSeconds / 60)
        if ($state -eq 'Stopped') {
            $reason = "The $TestHost test host stopped before the harness wrote its result."
        }
        $progressPath = Join-Path -Path $resultsPath -ChildPath 'progress.json'
        if (Test-Path -LiteralPath $progressPath) {
            $progress = Get-Content -LiteralPath $progressPath -Raw | ConvertFrom-Json
            $reason += " The last step was '$($progress.Step)': $($progress.Message)"
        }
        $result = [pscustomobject]@{
            SchemaVersion          = 1
            Mode                   = $Mode
            DetectionRule          = $DetectionRule
            DetectedAfterInstall   = $null
            DetectedAfterUninstall = $null
            ObservedApp            = $null
            Install                = $null
            Uninstall              = $null
            Leftovers              = @()
            Logs                   = @()
            Passed                 = $false
            Failures               = @($reason)
        }
    }
    $result | Add-Member -NotePropertyName 'RunPath' -NotePropertyValue $runPath -Force
    $result | Add-Member -NotePropertyName 'TestHost' -NotePropertyValue $TestHost -Force
    return $result
}
