function Start-SWBackgroundTask {
    <#
    .SYNOPSIS
    Runs Silentwrap commands in a background runspace, so the window stays responsive.

    .DESCRIPTION
    Starts a new runspace in this process, imports the Silentwrap module
    there and runs the script with the given parameters. The script is passed
    as text because a script block belongs to the runspace that created it.

    Read what it writes with Receive-SWBackgroundTask, and stop it with
    Stop-SWBackgroundTask.

    .PARAMETER Script
    The PowerShell to run, for example 'param($p) Invoke-Silentwrap @p'.

    .PARAMETER ArgumentList
    The values for the script's param() block, in order.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType('Silentwrap.BackgroundTask')]
    param(
        [Parameter(Mandatory)]
        [string]$Script,

        [object[]]$ArgumentList = @()
    )

    if (-not $PSCmdlet.ShouldProcess($Script, 'Start background task')) {
        return
    }

    $manifest = Join-Path -Path $script:SWModuleRoot -ChildPath 'Silentwrap.psd1'
    $runner = {
        param([string]$ModulePath, [string]$Body, [object[]]$Arguments)
        $ErrorActionPreference = 'Continue'
        $ProgressPreference = 'Continue'
        $InformationPreference = 'Continue'
        Import-Module -Name $ModulePath -ErrorAction Stop
        & ([scriptblock]::Create($Body)) @Arguments
    }

    # CreateDefault2 loads the built-in commands as modules, like a normal
    # console. Windows PowerShell 5.1's [powershell]::Create() default loads
    # them as snap-ins instead, which breaks PSAppDeployToolkit's import (it
    # lists commands by module) and Microsoft.PowerShell.Archive's resources
    # on non-US display languages.
    $runspace = [runspacefactory]::CreateRunspace([System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault2())
    $runspace.Open()
    $powershell = [powershell]::Create()
    $powershell.Runspace = $runspace
    [void]$powershell.AddScript($runner.ToString()).AddArgument($manifest).AddArgument($Script).AddArgument($ArgumentList)
    $handle = $powershell.BeginInvoke()

    $task = New-Object -TypeName PSObject -Property ([ordered]@{
            PowerShell       = $powershell
            Handle           = $handle
            StartedAt        = Get-Date
            InformationRead  = 0
            WarningRead      = 0
            ProgressRead     = 0
            Finished         = $false
            Stopped          = $false
        })
    $task.PSObject.TypeNames.Insert(0, 'Silentwrap.BackgroundTask')
    $task
}

function Receive-SWBackgroundTask {
    <#
    .SYNOPSIS
    Returns what a background task has written since the last call, and its result once it ends.

    .DESCRIPTION
    Messages are the status lines and warnings written since the last call,
    in order. Progress is the newest progress record, or $null. When the task
    has ended, Finished is $true, Output has what it returned, and Errors has
    its errors, including the one that stopped it. The runspace is then
    closed.

    .PARAMETER Task
    The task from Start-SWBackgroundTask.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$Task
    )

    $streams = $Task.PowerShell.Streams
    $messages = New-Object -TypeName System.Collections.Generic.List[object]

    $information = $streams.Information
    while ($Task.InformationRead -lt $information.Count) {
        $record = $information[$Task.InformationRead]
        $Task.InformationRead++
        $messages.Add([pscustomobject]@{ Kind = 'Information'; Text = [string]$record.MessageData })
    }
    $warnings = $streams.Warning
    while ($Task.WarningRead -lt $warnings.Count) {
        $record = $warnings[$Task.WarningRead]
        $Task.WarningRead++
        $messages.Add([pscustomobject]@{ Kind = 'Warning'; Text = 'WARNING: ' + $record.Message })
    }

    $progress = $null
    $records = $streams.Progress
    if ($records.Count -gt $Task.ProgressRead) {
        $progress = $records[$records.Count - 1]
        $Task.ProgressRead = $records.Count
    }

    $output = @()
    $errors = @()
    $finished = $false
    if (-not $Task.Finished -and $Task.Handle.IsCompleted) {
        $finished = $true
        $Task.Finished = $true
        try {
            $output = @($Task.PowerShell.EndInvoke($Task.Handle))
        }
        catch {
            $inner = $_.Exception
            while ($inner.InnerException -and $inner -is [System.Management.Automation.MethodInvocationException]) {
                $inner = $inner.InnerException
            }
            if (-not $Task.Stopped) {
                $errors += ConvertTo-SWFriendlyError -Exception $inner
            }
        }
        # A terminating error can be in both the error stream and the exception.
        $errors = @(@($streams.Error | ForEach-Object { ConvertTo-SWFriendlyError -Text $_.ToString() }) + $errors | Where-Object { $_ } | Select-Object -Unique)
        $runspace = $Task.PowerShell.Runspace
        $Task.PowerShell.Dispose()
        if ($null -ne $runspace) {
            $runspace.Dispose()
        }
    }

    [pscustomobject]@{
        Messages = $messages.ToArray()
        Progress = $progress
        Finished = $finished
        Stopped  = [bool]$Task.Stopped
        Output   = $output
        Errors   = $errors
    }
}

function Stop-SWBackgroundTask {
    <#
    .SYNOPSIS
    Asks a background task to stop.

    .DESCRIPTION
    Stopping runs the task's cleanup (finally blocks), which closes Windows
    Sandbox. It returns at once; Receive-SWBackgroundTask reports Finished
    when the task has stopped.

    .PARAMETER Task
    The task from Start-SWBackgroundTask.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [object]$Task
    )

    if ($Task.Finished -or -not $PSCmdlet.ShouldProcess('background task', 'Stop')) {
        return
    }
    $Task.Stopped = $true
    [void]$Task.PowerShell.BeginStop($null, $null)
}

function ConvertTo-SWFriendlyError {
    <#
    .SYNOPSIS
    Returns the message of an error without PowerShell's "-ErrorAction Stop" wrapper text.

    .DESCRIPTION
    An error written under -ErrorAction Stop reaches the window as "The
    running command stopped because the preference variable
    "ErrorActionPreference" or common parameter is set to Stop: <message>".
    Only the message means anything to the person, so the wrapper is
    removed.

    .PARAMETER Exception
    The exception to read.

    .PARAMETER Text
    An error text to clean, instead of an exception.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [object]$Exception,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$Text
    )

    if ($null -ne $Exception) {
        $Text = [string]$Exception.Message
        if ($Exception -is [System.Management.Automation.ActionPreferenceStopException] -and $null -ne $Exception.ErrorRecord) {
            $Text = $Exception.ErrorRecord.ToString()
        }
    }
    return ([regex]::Replace([string]$Text, '^The running command stopped because the preference variable "ErrorActionPreference" or common parameter is set to Stop: ', ''))
}
