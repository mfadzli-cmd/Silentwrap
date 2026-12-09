function ConvertTo-SWPsadtScript {
    <#
    .SYNOPSIS
    Fills in a PSADT v4 Invoke-AppDeployToolkit.ps1 template and returns the new text.

    .DESCRIPTION
    Uses the PowerShell parser, not text search, to find the places to change:

    - the values of the given keys in the $adtSession hashtable
    - the '## <Perform Installation tasks here>' comment in
      Install-ADTDeployment, and the matching comments for Uninstall and Repair,
      after which the generated code is inserted
    - the sample end-of-install prompt in Install-ADTDeployment, which is
      removed because Intune installs run silently

    Everything else in the template is left as it is. If a required place is
    missing, the function stops, because the template is not the one
    Silentwrap was built for.

    The template's signature block is removed: the script has changed, so the
    signature would no longer be valid.

    .PARAMETER TemplateText
    The text of Invoke-AppDeployToolkit.ps1.

    .PARAMETER SessionValue
    Hashtable of $adtSession key to the PowerShell expression to put there,
    for example @{ AppName = "'Contoso App'" }. Values must already be safe
    literals (see ConvertTo-SWPSLiteral).

    .PARAMETER TaskBlock
    Hashtable with the keys Install, Uninstall and Repair. Each value is the
    lines of code to insert, without indentation.

    .PARAMETER HeaderComment
    Lines to insert as ## comments above $adtSession.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$TemplateText,

        [Parameter(Mandatory)]
        [hashtable]$SessionValue,

        [Parameter(Mandatory)]
        [hashtable]$TaskBlock,

        [string[]]$HeaderComment = @()
    )

    $tokens = $null
    $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($TemplateText, [ref]$tokens, [ref]$parseErrors)
    if ($parseErrors.Count -gt 0) {
        throw "The PSADT template does not parse: $($parseErrors[0].Message)"
    }

    $newline = "`n"
    if ($TemplateText.Contains("`r`n")) {
        $newline = "`r`n"
    }
    $edits = New-Object -TypeName System.Collections.Generic.List[object]

    # The $adtSession = @{ ... } assignment at the top level of the script.
    $assignment = $ast.Find({
            param($node)
            $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and
            $node.Left.Extent.Text -eq '$adtSession' -and
            $node.Right -is [System.Management.Automation.Language.CommandExpressionAst] -and
            $node.Right.Expression -is [System.Management.Automation.Language.HashtableAst]
        }, $false)
    if ($null -eq $assignment) {
        throw 'The PSADT template has no $adtSession = @{ ... } hashtable.'
    }

    foreach ($key in $SessionValue.Keys) {
        $pair = $null
        foreach ($candidate in $assignment.Right.Expression.KeyValuePairs) {
            if ($candidate.Item1 -is [System.Management.Automation.Language.StringConstantExpressionAst] -and $candidate.Item1.Value -eq $key) {
                $pair = $candidate
            }
        }
        if ($null -eq $pair) {
            throw "The PSADT template has no '$key' in `$adtSession."
        }
        $edits.Add(@{ Start = $pair.Item2.Extent.StartOffset; End = $pair.Item2.Extent.EndOffset; Text = [string]$SessionValue[$key] })
    }

    if ($HeaderComment.Count -gt 0) {
        $header = ($HeaderComment | ForEach-Object { '## ' + $_ }) -join $newline
        $edits.Add(@{ Start = $assignment.Extent.StartOffset; End = $assignment.Extent.StartOffset; Text = $header + $newline })
    }

    # Insert the generated code after each task comment.
    $anchors = @{
        Install   = @{ Function = 'Install-ADTDeployment'; Comment = '## <Perform Installation tasks here>' }
        Uninstall = @{ Function = 'Uninstall-ADTDeployment'; Comment = '## <Perform Uninstallation tasks here>' }
        Repair    = @{ Function = 'Repair-ADTDeployment'; Comment = '## <Perform Repair tasks here>' }
    }
    foreach ($task in @('Install', 'Uninstall', 'Repair')) {
        if (-not $TaskBlock.ContainsKey($task)) {
            throw "TaskBlock has no '$task' code."
        }
        $anchor = $anchors[$task]
        $function = $ast.Find({
                param($node)
                $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $anchor.Function
            }, $true)
        if ($null -eq $function) {
            throw "The PSADT template has no $($anchor.Function) function."
        }

        $comments = @($tokens | Where-Object {
                $_.Kind -eq [System.Management.Automation.Language.TokenKind]::Comment -and
                $_.Text.Trim() -eq $anchor.Comment -and
                $_.Extent.StartOffset -ge $function.Extent.StartOffset -and
                $_.Extent.EndOffset -le $function.Extent.EndOffset
            })
        if ($comments.Count -ne 1) {
            throw "The PSADT template should have one '$($anchor.Comment)' comment in $($anchor.Function), but has $($comments.Count)."
        }

        $indent = ' ' * ($comments[0].Extent.StartColumnNumber - 1)
        $lines = @($TaskBlock[$task] | ForEach-Object { if ($_) { $indent + $_ } else { '' } })
        $edits.Add(@{ Start = $comments[0].Extent.EndOffset; End = $comments[0].Extent.EndOffset; Text = $newline + ($lines -join $newline) })

        # Remove the sample end-of-install prompt, if it is there.
        if ($task -eq 'Install') {
            $prompt = $function.Find({
                    param($node)
                    $node -is [System.Management.Automation.Language.IfStatementAst] -and
                    $node.Extent.Text -match 'Show-ADTInstallationPrompt' -and
                    $node.Extent.Text -match 'You can customize text'
                }, $true)
            if ($null -ne $prompt) {
                $edits.Add(@{ Start = $prompt.Extent.StartOffset; End = $prompt.Extent.EndOffset; Text = '## Silentwrap removed the sample end-of-install prompt. Intune installs run silently.' })
            }
        }
    }

    # Apply the edits from the end of the text backwards, so earlier offsets stay valid.
    $text = $TemplateText
    foreach ($edit in ($edits | Sort-Object -Property { $_.Start } -Descending)) {
        $text = $text.Substring(0, $edit.Start) + $edit.Text + $text.Substring($edit.End)
    }

    $signature = $text.IndexOf('# SIG # Begin signature block', [System.StringComparison]::Ordinal)
    if ($signature -ge 0) {
        $text = $text.Substring(0, $signature).TrimEnd() + $newline
    }

    return $text
}
