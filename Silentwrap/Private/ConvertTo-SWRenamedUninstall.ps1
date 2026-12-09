function ConvertTo-SWRenamedUninstall {
    <#
    .SYNOPSIS
    Changes the -Name of the Uninstall-ADTApplication call in a generated script.

    .DESCRIPTION
    Used after the Sandbox test has seen the name an app really registers
    under in Add or Remove Programs. Only the value after -Name in the one
    Uninstall-ADTApplication call in Uninstall-ADTDeployment changes; it is
    found with the PowerShell parser and written as a quoted literal.

    .PARAMETER ScriptText
    The text of Invoke-AppDeployToolkit.ps1.

    .PARAMETER DisplayName
    The new name.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$ScriptText,

        [Parameter(Mandatory)]
        [string]$DisplayName
    )

    $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($ScriptText, [ref]$null, [ref]$parseErrors)
    if ($parseErrors.Count -gt 0) {
        throw "The script does not parse: $($parseErrors[0].Message)"
    }
    $function = $ast.Find({
            param($node)
            $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Uninstall-ADTDeployment'
        }, $true)
    if ($null -eq $function) {
        throw 'The script has no Uninstall-ADTDeployment function.'
    }
    $calls = @($function.FindAll({
                param($node)
                $node -is [System.Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'Uninstall-ADTApplication'
            }, $true))
    if ($calls.Count -ne 1) {
        throw "The script should have one Uninstall-ADTApplication call in Uninstall-ADTDeployment, but has $($calls.Count)."
    }

    $elements = $calls[0].CommandElements
    for ($i = 0; $i -lt $elements.Count - 1; $i++) {
        $element = $elements[$i]
        if ($element -is [System.Management.Automation.Language.CommandParameterAst] -and $element.ParameterName -eq 'Name') {
            $argument = $elements[$i + 1]
            $literal = ConvertTo-SWPSLiteral -Value $DisplayName
            return $ScriptText.Substring(0, $argument.Extent.StartOffset) + $literal + $ScriptText.Substring($argument.Extent.EndOffset)
        }
    }
    throw 'The Uninstall-ADTApplication call has no -Name value.'
}
