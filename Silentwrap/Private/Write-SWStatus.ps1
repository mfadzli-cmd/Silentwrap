function Write-SWStatus {
    <#
    .SYNOPSIS
    Writes one line of Invoke-Silentwrap's progress to the console.

    .DESCRIPTION
    Status lines are for the person watching the run, so they go to the host
    (the information stream, number 6) and never into the pipeline: a script
    that captures the result object gets only the object. Invoke-Silentwrap
    -Quiet turns them off, and 6>$null hides them too.

    .PARAMETER Step
    The step label, for example '[1/5] Identify'. Left out for a follow-up
    line, which is indented under the step's text.

    .PARAMETER NoIndent
    Writes the message at the start of the line, for headings and the summary.

    .PARAMETER Message
    The text.

    .PARAMETER Color
    The text colour, where the console has colours.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'Status for the person running the command; it is redirectable and -Quiet turns it off.')]
    [CmdletBinding()]
    param(
        [string]$Step = '',

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Message,

        [ConsoleColor]$Color,

        [switch]$NoIndent
    )

    $line = '{0,-15} {1}' -f $Step, $Message
    if ($NoIndent) {
        $line = $Message
    }
    if ($PSBoundParameters.ContainsKey('Color')) {
        Write-Host $line -ForegroundColor $Color
    }
    else {
        Write-Host $line
    }
}
