function Get-SWLogExcerpt {
    <#
    .SYNOPSIS
    Picks the lines of a log that help explain a failed install or uninstall.

    .DESCRIPTION
    Keeps the lines that mention errors, exit codes, return values and the
    commands that ran, then the last lines of the log, in their original
    order and without repeats. Each line is cut to 300 characters and the
    whole excerpt to -MaxCharacters. Control characters are removed.

    .PARAMETER Text
    The log text.

    .PARAMETER MaxCharacters
    The longest excerpt to return.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyString()]
        [string]$Text,

        [ValidateRange(200, 100000)]
        [int]$MaxCharacters = 4000
    )

    if (-not $Text) {
        return ''
    }
    $pattern = 'error|fail|exception|exit ?code|return ?value 3|returned|denied|not found|cannot|could not|timed? ?out|warning|executing|start-adtprocess|uninstall-adtapplication|commandline|command line|reboot|restart|1603|1618|1619|1625|1638'
    $lines = @($Text -split "`r?`n" | ForEach-Object { [regex]::Replace($_, '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]', '').TrimEnd() } | Where-Object { $_ })
    $keep = New-Object -TypeName 'System.Collections.Generic.SortedSet[int]'
    $matched = 0
    for ($i = 0; $i -lt $lines.Count -and $matched -lt 60; $i++) {
        if ($lines[$i] -match $pattern) {
            [void]$keep.Add($i)
            $matched++
        }
    }
    for ($i = [Math]::Max(0, $lines.Count - 25); $i -lt $lines.Count; $i++) {
        [void]$keep.Add($i)
    }

    $builder = New-Object -TypeName System.Text.StringBuilder
    $previous = -1
    foreach ($index in $keep) {
        $line = $lines[$index]
        if ($line.Length -gt 300) {
            $line = $line.Substring(0, 300) + '...'
        }
        if ($previous -ge 0 -and $index -gt $previous + 1) {
            $line = '[...]' + "`n" + $line
        }
        if ($builder.Length + $line.Length + 1 -gt $MaxCharacters) {
            [void]$builder.Append('[cut]')
            break
        }
        [void]$builder.Append($line).Append("`n")
        $previous = $index
    }
    return $builder.ToString().TrimEnd()
}

function Hide-SWLocalIdentity {
    <#
    .SYNOPSIS
    Replaces user and computer names in text that will be sent to an AI provider.

    .PARAMETER Text
    The text.

    .PARAMETER Name
    Further names to replace, such as the Sandbox's computer name.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyString()]
        [AllowNull()]
        [string]$Text,

        [string[]]$Name = @()
    )

    if (-not $Text) {
        return [string]$Text
    }
    # A profile folder names its user, so the folder name goes first.
    $result = [regex]::Replace($Text, '(?i)([\\/]Users[\\/])(?!(Public|Default|All Users)(?=$|[\\/\s"'',]))[^\\/\s"'',]+', '$1<user>')
    # Longest first, so a name that contains another is replaced whole.
    $names = @(@(@($env:USERNAME, $env:USER, $env:COMPUTERNAME, $env:USERDOMAIN) + $Name | Where-Object { $_ -and $_.Length -ge 3 } | Select-Object -Unique) | Sort-Object -Property Length -Descending)
    foreach ($item in $names) {
        $result = [regex]::Replace($result, [regex]::Escape($item), '<name>', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    }
    return $result
}

function ConvertTo-SWAITestEvidence {
    <#
    .SYNOPSIS
    Collects what an AI provider needs to diagnose a failed package test.

    .DESCRIPTION
    From the package's silentwrap.json and the last test run: the switches
    tested so far and how each test failed, the exit codes, outcomes and
    detection results of the last test, the Add or Remove Programs entries
    the install created, and excerpts of the PSAppDeployToolkit and Windows
    Installer logs. User and computer names are replaced. Nothing else
    about this PC is included. The same evidence is shown before sending
    and saved in the report.

    .PARAMETER Metadata
    The package's silentwrap.json, as an object.
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory)]
        [object]$Metadata
    )

    $tests = @(Get-SWPropertyValue $Metadata 'Tests' | Where-Object { $null -ne $_ })
    $test = $null
    $run = $null
    $runPath = $null
    if ($tests.Count -gt 0) {
        $test = $tests[$tests.Count - 1]
        $runs = @(Get-SWPropertyValue $test 'Runs' | Where-Object { $_ -and $_.Mode -eq 'Test' })
        if ($runs.Count -gt 0) {
            $runPath = [string]$runs[$runs.Count - 1].RunPath
            $resultPath = Join-Path -Path $runPath -ChildPath 'results/result.json'
            if (Test-Path -LiteralPath $resultPath -PathType Leaf) {
                $run = Get-Content -LiteralPath $resultPath -Raw | ConvertFrom-Json
            }
        }
    }
    $names = @([string](Get-SWPropertyValue $run 'ComputerName') | Where-Object { $_ })
    $hide = {
        param($Value, [int]$Length = 300)
        $text = Hide-SWLocalIdentity -Text ([string]$Value) -Name $names
        if ($text.Length -gt $Length) {
            $text = $text.Substring(0, $Length) + '...'
        }
        return $text
    }
    $entry = {
        param($Item)
        if ($null -eq $Item) {
            return $null
        }
        [ordered]@{
            DisplayName          = & $hide (Get-SWPropertyValue $Item 'DisplayName')
            DisplayVersion       = & $hide (Get-SWPropertyValue $Item 'DisplayVersion')
            Publisher            = & $hide (Get-SWPropertyValue $Item 'Publisher')
            Hive                 = & $hide (Get-SWPropertyValue $Item 'Hive')
            UninstallString      = & $hide (Get-SWPropertyValue $Item 'UninstallString')
            QuietUninstallString = & $hide (Get-SWPropertyValue $Item 'QuietUninstallString')
        }
    }
    $outcome = {
        param($Step)
        if ($null -eq $Step) {
            return $null
        }
        [ordered]@{
            ExitCode        = Get-SWPropertyValue $Step 'ExitCode'
            Outcome         = [string](Get-SWPropertyValue $Step 'Outcome')
            DurationSeconds = Get-SWPropertyValue $Step 'DurationSeconds'
        }
    }

    # Every combination tested so far, oldest first; the current package is last.
    $tried = New-Object -TypeName System.Collections.Generic.List[object]
    foreach ($attempt in @(Get-SWPropertyValue $Metadata 'PreviousAttempts' | Where-Object { $_ })) {
        $tried.Add([ordered]@{
                Source             = [string](Get-SWPropertyValue $attempt 'SwitchesSource')
                InstallArguments   = [string](Get-SWPropertyValue $attempt 'InstallArguments')
                UninstallArguments = [string](Get-SWPropertyValue $attempt 'UninstallArguments')
                Failures           = @(@(Get-SWPropertyValue $attempt 'Failures') | Where-Object { $_ } | ForEach-Object { & $hide $_ })
            })
    }
    $tried.Add([ordered]@{
            Source             = [string](Get-SWPropertyValue $Metadata 'Installer.SwitchesSource')
            InstallArguments   = [string](Get-SWPropertyValue $Metadata 'Installer.InstallArguments')
            UninstallArguments = [string](Get-SWPropertyValue $Metadata 'Installer.UninstallArguments')
            Failures           = @(@(Get-SWPropertyValue $test 'Failures') | Where-Object { $_ } | ForEach-Object { & $hide $_ })
        })

    # Log excerpts: the PSAppDeployToolkit logs first, then the others, within a total budget.
    $logs = New-Object -TypeName System.Collections.Generic.List[object]
    if ($runPath) {
        $logFolder = Join-Path -Path $runPath -ChildPath 'results/logs'
        if (Test-Path -LiteralPath $logFolder) {
            $files = @(Get-ChildItem -LiteralPath $logFolder -File | Sort-Object -Property @{ Expression = { $_.Name -notmatch 'PSAppDeployToolkit|_Install|_Uninstall' } }, Name | Select-Object -First 4)
            $budget = 12000
            foreach ($file in $files) {
                if ($budget -lt 500) {
                    break
                }
                $text = ''
                try {
                    # ReadAllText follows the byte order mark, so UTF-16 MSI logs read correctly.
                    $text = [System.IO.File]::ReadAllText($file.FullName)
                }
                catch {
                    Write-Verbose "Could not read the log '$($file.Name)': $($_.Exception.Message)"
                }
                $excerpt = Hide-SWLocalIdentity -Text (Get-SWLogExcerpt -Text $text -MaxCharacters ([Math]::Min(4000, $budget))) -Name $names
                if ($excerpt) {
                    $logs.Add([ordered]@{ Name = (& $hide $file.Name 120); Excerpt = $excerpt })
                    $budget -= $excerpt.Length
                }
            }
        }
    }

    return [ordered]@{
        TriedSwitches = $tried.ToArray()
        TestEvidence  = [ordered]@{
            TestHost               = [string](Get-SWPropertyValue $test 'TestHost')
            Install                = & $outcome (Get-SWPropertyValue $run 'Install')
            DetectedAfterInstall   = Get-SWPropertyValue $run 'DetectedAfterInstall'
            Uninstall              = & $outcome (Get-SWPropertyValue $run 'Uninstall')
            DetectedAfterUninstall = Get-SWPropertyValue $run 'DetectedAfterUninstall'
            UninstallDisplayName   = & $hide (Get-SWPropertyValue $Metadata 'App.UninstallDisplayName')
            ObservedApp            = & $entry (Get-SWPropertyValue $run 'ObservedApp')
            AddedEntries           = @(@(Get-SWPropertyValue $run 'AddedEntries' | Where-Object { $_ }) | Select-Object -First 5 | ForEach-Object { & $entry $_ })
            Failures               = @(@(Get-SWPropertyValue $test 'Failures') | Where-Object { $_ } | ForEach-Object { & $hide $_ })
            Logs                   = $logs.ToArray()
        }
    }
}
