# Safety rules for switches that an AI suggests.
#
# An AI answer is only a suggestion: it must pass these checks before
# Silentwrap uses it, and then the Sandbox test like any other switches. Each
# rule is a case-insensitive regular expression that must NOT match the
# install or uninstall arguments. The reason is shown to the person.
@{
    SchemaVersion    = 1

    # Longer arguments are rejected outright.
    MaxLength        = 400

    # How many times AI may propose new switches after failed tests of one
    # package (Get-SWAIFixSuggestion). Each attempt is a full Sandbox test.
    MaxFixAttempts   = 3

    Rules            = @(
        @{ Pattern = '[\x00-\x1F\x7F]'; Reason = 'contains a line break or another control character' }
        @{ Pattern = '[&|;<>`^]'; Reason = 'chains, pipes or redirects commands (& | ; < > ` ^)' }
        @{ Pattern = '\$\(|\$\{|\$env:'; Reason = 'contains PowerShell expressions' }
        @{ Pattern = '%[^%\s]+%'; Reason = 'uses an environment variable' }
        @{ Pattern = '(^|[\s"''=/\\])(cmd|command|powershell|pwsh|wscript|cscript|mshta|rundll32|regsvr32|bitsadmin|certutil|curl|wget|bash|wsl|schtasks|reg|net|sc|start)(\.exe)?(?=$|[\s"''])'; Reason = 'starts another program or shell' }
        @{ Pattern = '\.(ps1|psm1|bat|cmd|vbs|vbe|js|jse|wsf|wsh|hta|lnk|scr)\b'; Reason = 'refers to a script file' }
        @{ Pattern = '[a-z][a-z0-9+.-]*://|\bwww\.'; Reason = 'contains a URL' }
        @{ Pattern = '(^|[\s"''=])[a-z]:[\\/]|\\\\|(^|[\\/\s"''=])\.\.[\\/]'; Reason = 'contains a path outside the package' }
        @{ Pattern = 'forcerestart|promptrestart|[/-]reboot\b|reboot\s*=\s*(f|force)\b|shutdown|[/-]restart\b'; Reason = 'forces or prompts for a restart' }
    )
}
