function New-SWIntuneWin {
    <#
    .SYNOPSIS
    Builds the .intunewin file for a package that passed its test.

    .DESCRIPTION
    Runs Microsoft's IntuneWinAppUtil.exe on the package's Package folder,
    with Invoke-AppDeployToolkit.exe as the setup file, and writes the
    result to <package>\Output\<package name>.intunewin.

    Only a proven package is built. The command stops when:
    - the package has never been tested, or its last test failed
    - the Package folder has changed since that test (its hash differs
      from the one Test-SWPackage saved)

    IntuneWinAppUtil.exe is not bundled. The pinned version is downloaded
    from Microsoft's GitHub repository into the Silentwrap cache, and before
    every use its SHA256 is compared with the pinned hash and its
    Authenticode signature must be valid and from Microsoft Corporation.

    The file name, size and SHA256 of the .intunewin are saved in
    silentwrap.json for the report.

    .PARAMETER PackageRoot
    The package folder made by New-SWPackage (the one with silentwrap.json).
    Accepts the output of New-SWPackage or Test-SWPackage from the pipeline.

    .EXAMPLE
    New-SWIntuneWin -PackageRoot C:\Packages\Notepad_8.9

    Builds C:\Packages\Notepad_8.9\Output\Notepad_8.9.intunewin.

    .EXAMPLE
    New-SWPackage -Path .\setup.exe -OutputPath C:\Packages | Test-SWPackage | Where-Object Passed | New-SWIntuneWin

    Packages, proves and builds in one line.

    .OUTPUTS
    Silentwrap.IntuneWin
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType('Silentwrap.IntuneWin')]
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
        $metadataPath = Join-Path -Path $root -ChildPath 'silentwrap.json'
        $packagePath = Join-Path -Path $root -ChildPath 'Package'
        $metadata = Get-Content -LiteralPath $metadataPath -Raw | ConvertFrom-Json

        $tests = @(Get-SWPropertyValue $metadata 'Tests' | Where-Object { $null -ne $_ })
        if ($tests.Count -eq 0) {
            Write-Error -Message 'This package has not been tested. Run Test-SWPackage first: Silentwrap only builds a package that passed its test.' -Category InvalidOperation -TargetObject $root
            return
        }
        $lastTest = $tests[$tests.Count - 1]
        if (-not $lastTest.Passed) {
            Write-Error -Message "The last test of this package failed, so it is not built. Failures: $(@($lastTest.Failures) -join ' ')" -Category InvalidOperation -TargetObject $root
            return
        }
        $currentHash = Get-SWFolderHash -Path $packagePath
        if ($currentHash -ne $lastTest.PackageHash) {
            Write-Error -Message 'The Package folder has changed since it was tested, so it is not built. Run Test-SWPackage again.' -Category InvalidOperation -TargetObject $root
            return
        }
        if (-not (Test-SWIsWindows)) {
            Write-Error -Message 'Building a .intunewin file needs Windows.' -Category NotImplemented -TargetObject $root
            return
        }

        $outputPath = Join-Path -Path $root -ChildPath 'Output'
        $name = Split-Path -Path $root -Leaf
        $target = Join-Path -Path $outputPath -ChildPath ($name + '.intunewin')
        if (-not $PSCmdlet.ShouldProcess($target, 'Build the .intunewin file')) {
            return
        }

        $tool = Get-SWIntuneWinAppUtil
        $pin = $script:SWDependencies.IntuneWinAppUtil
        New-Item -ItemType Directory -Path $outputPath -Force | Out-Null
        Get-ChildItem -LiteralPath $outputPath -Filter '*.intunewin' -File | Remove-Item -Force

        $setupFile = Join-Path -Path $packagePath -ChildPath 'Invoke-AppDeployToolkit.exe'
        $logPath = Join-Path -Path $outputPath -ChildPath 'IntuneWinAppUtil.log'
        $exitCode = Invoke-SWIntuneWinAppUtil -ToolPath $tool -SourceFolder $packagePath -SetupFile $setupFile -OutputFolder $outputPath -LogPath $logPath
        $built = Join-Path -Path $outputPath -ChildPath 'Invoke-AppDeployToolkit.intunewin'
        if ($exitCode -ne 0 -or -not (Test-Path -LiteralPath $built -PathType Leaf)) {
            Write-Error -Message "IntuneWinAppUtil.exe ended with exit code $exitCode and did not create the .intunewin file. See '$logPath'." -Category InvalidResult -TargetObject $root
            return
        }
        Move-Item -LiteralPath $built -Destination $target -Force

        $file = Get-Item -LiteralPath $target
        $record = [ordered]@{
            FileName                = $file.Name
            FileSize                = $file.Length
            Sha256                  = (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash
            SetupFile               = 'Invoke-AppDeployToolkit.exe'
            BuiltAt                 = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
            PackageHash             = $currentHash
            IntuneWinAppUtilVersion = $pin.Version
            IntuneWinAppUtilSha256  = $pin.Sha256
        }
        $metadata | Add-Member -NotePropertyName 'IntuneWin' -NotePropertyValue $record -Force
        [System.IO.File]::WriteAllText($metadataPath, ($metadata | ConvertTo-Json -Depth 10), (New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false))

        $output = New-Object -TypeName PSObject -Property ([ordered]@{
                IntuneWinPath           = $target
                PackageRoot             = $root
                FileSize                = $record.FileSize
                Sha256                  = $record.Sha256
                SetupFile               = $record.SetupFile
                IntuneWinAppUtilVersion = $record.IntuneWinAppUtilVersion
            })
        $output.PSObject.TypeNames.Insert(0, 'Silentwrap.IntuneWin')
        $output
    }
}
