function Test-SWMicrosoftSignature {
    <#
    .SYNOPSIS
    Checks that a file has a valid Authenticode signature from the expected organisation.

    .DESCRIPTION
    Returns $null when the signature is valid and the signing certificate's
    organisation (O=) is Signer. Otherwise returns the reason. Valid means
    Windows trusts the whole certificate chain and the file has not changed
    since it was signed.

    .PARAMETER Path
    The file to check.

    .PARAMETER Signer
    The organisation that must have signed it.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [string]$Signer
    )

    $signature = Get-AuthenticodeSignature -FilePath $Path
    if ($signature.Status -ne [System.Management.Automation.SignatureStatus]::Valid) {
        return "its Authenticode signature is not valid (status: $($signature.Status). $($signature.StatusMessage))"
    }
    $subject = [string]$signature.SignerCertificate.Subject
    $organisation = [regex]::Match($subject, '(?:^|,\s*)O=("[^"]*"|[^,]*)').Groups[1].Value.Trim('"')
    if ($organisation -ne $Signer) {
        return "it is signed by '$subject', not by $Signer"
    }
    return $null
}

function Test-SWIntuneWinAppUtilFile {
    <#
    .SYNOPSIS
    Returns $null when a file is the pinned IntuneWinAppUtil.exe, or the reason it is not.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    $pin = $script:SWDependencies.IntuneWinAppUtil
    $hash = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
    if ($hash -ne $pin.Sha256) {
        return "its SHA256 is $hash, but $($pin.Sha256) is pinned for version $($pin.Version)"
    }
    return Test-SWMicrosoftSignature -Path $Path -Signer $pin.Signer
}

function Get-SWIntuneWinAppUtil {
    <#
    .SYNOPSIS
    Returns the path to a checked copy of the pinned IntuneWinAppUtil.exe.

    .DESCRIPTION
    IntuneWinAppUtil.exe is Microsoft's tool that builds .intunewin files.
    Silentwrap never bundles it. The pinned version is downloaded from
    Microsoft's GitHub repository (microsoft/Microsoft-Win32-Content-Prep-Tool)
    into the Silentwrap cache.

    The file is checked every time it is used, not only after download:
    its SHA256 must match the pinned hash, and its Authenticode signature
    must be valid and from Microsoft Corporation. A cached copy that fails
    the check is deleted and downloaded again; a download that fails it is
    deleted and the command stops.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $pin = $script:SWDependencies.IntuneWinAppUtil
    $folder = Join-Path -Path (Get-SWCachePath) -ChildPath ('Tools/IntuneWinAppUtil/{0}' -f $pin.Version)
    $path = Join-Path -Path $folder -ChildPath 'IntuneWinAppUtil.exe'

    if (Test-Path -LiteralPath $path -PathType Leaf) {
        $problem = Test-SWIntuneWinAppUtilFile -Path $path
        if (-not $problem) {
            return $path
        }
        Write-Warning "The cached IntuneWinAppUtil.exe was deleted and will be downloaded again, because $problem."
        Remove-Item -LiteralPath $path -Force
    }

    New-Item -ItemType Directory -Path $folder -Force | Out-Null
    $download = Join-Path -Path $folder -ChildPath ('IntuneWinAppUtil.{0}.download' -f [guid]::NewGuid().ToString('N'))
    Write-Verbose "Downloading IntuneWinAppUtil $($pin.Version) from $($pin.Url)."
    $previousProgress = $ProgressPreference
    $ProgressPreference = 'SilentlyContinue'
    try {
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -Uri $pin.Url -OutFile $download -UseBasicParsing -ErrorAction Stop
    }
    catch {
        Remove-Item -LiteralPath $download -Force -ErrorAction SilentlyContinue
        throw "Could not download IntuneWinAppUtil.exe from $($pin.Url): $($_.Exception.Message)"
    }
    finally {
        $ProgressPreference = $previousProgress
    }

    $problem = Test-SWIntuneWinAppUtilFile -Path $download
    if ($problem) {
        Remove-Item -LiteralPath $download -Force
        throw "The downloaded IntuneWinAppUtil.exe was deleted and not used, because $problem."
    }
    Move-Item -LiteralPath $download -Destination $path -Force
    return $path
}

function Invoke-SWIntuneWinAppUtil {
    <#
    .SYNOPSIS
    Runs IntuneWinAppUtil.exe and returns its exit code.

    .PARAMETER ToolPath
    IntuneWinAppUtil.exe.

    .PARAMETER SourceFolder
    The folder to package.

    .PARAMETER SetupFile
    The setup file in SourceFolder.

    .PARAMETER OutputFolder
    Where the .intunewin file is written.

    .PARAMETER LogPath
    Where the tool's output is saved.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)]
        [string]$ToolPath,

        [Parameter(Mandatory)]
        [string]$SourceFolder,

        [Parameter(Mandatory)]
        [string]$SetupFile,

        [Parameter(Mandatory)]
        [string]$OutputFolder,

        [Parameter(Mandatory)]
        [string]$LogPath
    )

    # -q: quiet mode, which overwrites an existing output file instead of asking.
    $arguments = @('-c', ('"{0}"' -f $SourceFolder), '-s', ('"{0}"' -f $SetupFile), '-o', ('"{0}"' -f $OutputFolder), '-q')
    $errorLog = $LogPath + '.err'
    $process = Start-Process -FilePath $ToolPath -ArgumentList $arguments -Wait -PassThru -NoNewWindow -RedirectStandardOutput $LogPath -RedirectStandardError $errorLog
    if ((Test-Path -LiteralPath $errorLog) -and (Get-Item -LiteralPath $errorLog).Length -gt 0) {
        Add-Content -LiteralPath $LogPath -Value (Get-Content -LiteralPath $errorLog -Raw)
    }
    Remove-Item -LiteralPath $errorLog -Force -ErrorAction SilentlyContinue
    return $process.ExitCode
}

function Get-SWFolderHash {
    <#
    .SYNOPSIS
    Returns one SHA256 hash for the content of a folder.

    .DESCRIPTION
    Hashes the list of every file's relative path and SHA256, sorted the
    same way on every machine. Any added, removed, renamed or changed file
    changes the result. Test-SWPackage saves it, and New-SWIntuneWin
    compares it, so only the package that was tested gets built.

    .PARAMETER Path
    The folder.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    $root = (Resolve-Path -LiteralPath $Path).Path.TrimEnd('\', '/')
    $lines = New-Object -TypeName System.Collections.Generic.List[string]
    foreach ($file in Get-ChildItem -LiteralPath $root -Recurse -File -Force) {
        $relative = $file.FullName.Substring($root.Length + 1).Replace('\', '/')
        $lines.Add(('{0}|{1}' -f $relative, (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash))
    }
    $sorted = [string[]]$lines.ToArray()
    [System.Array]::Sort($sorted, [System.StringComparer]::Ordinal)

    $bytes = [System.Text.Encoding]::UTF8.GetBytes(($sorted -join "`n"))
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        return ([System.BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '')
    }
    finally {
        $sha.Dispose()
    }
}
