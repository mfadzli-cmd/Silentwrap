function Export-SWReport {
    <#
    .SYNOPSIS
    Writes the test report and the Intune app settings for a package.

    .DESCRIPTION
    Writes two files next to the package:

    - report.md: what was tested, how and with which result, the Intune
      settings, the detection rule, the evidence for the installer type and
      the log files. It is written for every package, passed or not, so it
      can be attached to a change request.
    - intune.json: the Intune Win32 app settings, with the property names of
      Microsoft Graph's win32LobApp. It is only written for a package whose
      last test passed, because its detection rule must be proven.

    .PARAMETER PackageRoot
    The package folder made by New-SWPackage (the one with silentwrap.json).
    Accepts the output of the other Silentwrap commands from the pipeline.

    .EXAMPLE
    Export-SWReport -PackageRoot C:\Packages\Notepad_8.9

    Writes report.md and intune.json in C:\Packages\Notepad_8.9.

    .EXAMPLE
    (Export-SWReport -PackageRoot C:\Packages\Notepad_8.9).IntuneApp

    Shows the Intune settings to enter in the Intune admin center.

    .OUTPUTS
    Silentwrap.Report
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType('Silentwrap.Report')]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipelineByPropertyName)]
        [Alias('Path')]
        [ValidateNotNullOrEmpty()]
        [string]$PackageRoot
    )

    process {
        $metadataPath = Join-Path -Path $PackageRoot -ChildPath 'silentwrap.json'
        if (-not (Test-Path -LiteralPath $metadataPath -PathType Leaf)) {
            Write-Error -Message "'$PackageRoot' is not a Silentwrap package: it has no silentwrap.json. Create one with New-SWPackage." -Category ObjectNotFound -TargetObject $PackageRoot
            return
        }
        $root = (Resolve-Path -LiteralPath $PackageRoot).Path
        $metadata = Get-Content -LiteralPath (Join-Path -Path $root -ChildPath 'silentwrap.json') -Raw | ConvertFrom-Json

        $tests = @(Get-SWPropertyValue $metadata 'Tests' | Where-Object { $null -ne $_ })
        $test = $null
        $runResult = $null
        $logFiles = @()
        if ($tests.Count -gt 0) {
            $test = $tests[$tests.Count - 1]
            $runs = @($test.Runs | Where-Object { $_.Mode -eq 'Test' })
            if ($runs.Count -gt 0) {
                $runPath = [string]$runs[$runs.Count - 1].RunPath
                $resultPath = Join-Path -Path $runPath -ChildPath 'results/result.json'
                if (Test-Path -LiteralPath $resultPath -PathType Leaf) {
                    $runResult = Get-Content -LiteralPath $resultPath -Raw | ConvertFrom-Json
                }
                $logFolder = Join-Path -Path $runPath -ChildPath 'results/logs'
                if (Test-Path -LiteralPath $logFolder) {
                    $logFiles = @(Get-ChildItem -LiteralPath $logFolder -File | ForEach-Object {
                            $_.FullName.Substring($root.Length + 1).Replace('\', '/')
                        })
                }
            }
        }

        $passed = $null -ne $test -and [bool]$test.Passed -and $null -ne (Get-SWPropertyValue $metadata 'DetectionRule')
        $intuneApp = $null
        if ($passed) {
            $intuneApp = ConvertTo-SWIntuneApp -Metadata $metadata
        }
        $report = ConvertTo-SWReportMarkdown -Metadata $metadata -RunResult $runResult -IntuneApp $intuneApp -LogFile $logFiles

        $reportPath = Join-Path -Path $root -ChildPath 'report.md'
        $intunePath = Join-Path -Path $root -ChildPath 'intune.json'
        if (-not $PSCmdlet.ShouldProcess($root, 'Write report.md and intune.json')) {
            return
        }
        $utf8 = New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false
        [System.IO.File]::WriteAllText($reportPath, $report, $utf8)

        if ($passed) {
            $intune = [ordered]@{
                SchemaVersion = 1
                Note          = "Intune Win32 app settings in the shape of Microsoft Graph's win32LobApp. Silentwrap does not upload anything."
                GeneratedBy   = 'Silentwrap ' + $MyInvocation.MyCommand.Module.Version.ToString()
                TestedAt      = $test.FinishedAt
                TestHost      = $test.TestHost
                win32LobApp   = $intuneApp
                IntuneWin     = Get-SWPropertyValue $metadata 'IntuneWin'
            }
            [System.IO.File]::WriteAllText($intunePath, ($intune | ConvertTo-Json -Depth 10), $utf8)
        }
        else {
            $intunePath = $null
            if (Test-Path -LiteralPath (Join-Path -Path $root -ChildPath 'intune.json')) {
                # An intune.json from an earlier passed test no longer describes a proven package.
                Remove-Item -LiteralPath (Join-Path -Path $root -ChildPath 'intune.json') -Force
            }
            Write-Warning 'intune.json was not written, because the package has not passed its test.'
        }

        $output = New-Object -TypeName PSObject -Property ([ordered]@{
                PackageRoot    = $root
                Passed         = $passed
                ReportPath     = $reportPath
                IntuneJsonPath = $intunePath
                IntuneApp      = $intuneApp
            })
        $output.PSObject.TypeNames.Insert(0, 'Silentwrap.Report')
        $output
    }
}
