function ConvertTo-SWIntuneApp {
    <#
    .SYNOPSIS
    Builds the Intune Win32 app settings for a proven package.

    .DESCRIPTION
    Returns an ordered dictionary that uses the property names of Microsoft
    Graph's win32LobApp resource, so a later upload step can send it as it
    is. Silentwrap itself uploads nothing.

    - Install behaviour is System, and the restart behaviour follows the
      return codes, which are Intune's defaults.
    - The detection rule is the one the test proved: an MSI ProductCode
      rule, or a registry rule on the app's uninstall key.
    - Architecture is x64 only, because the test ran on 64-bit Windows.
    - Version and publisher are what the app registered in Add or Remove
      Programs during the test, when known, because that is what devices show.

    .PARAMETER Metadata
    The content of silentwrap.json.
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory)]
        [object]$Metadata
    )

    $rule = Get-SWPropertyValue $Metadata 'DetectionRule'
    $type = Get-SWPropertyValue $rule 'Type'
    if ($type -eq 'MsiProductCode') {
        $graphRule = [ordered]@{
            '@odata.type'          = '#microsoft.graph.win32LobAppProductCodeRule'
            ruleType               = 'detection'
            productCode            = Get-SWPropertyValue $rule 'ProductCode'
            productVersionOperator = 'notConfigured'
            productVersion         = $null
        }
    }
    elseif ($type -eq 'Registry') {
        $isVersion = (Get-SWPropertyValue $rule 'Operator') -eq 'VersionGreaterThanOrEqual'
        $graphRule = [ordered]@{
            '@odata.type'        = '#microsoft.graph.win32LobAppRegistryRule'
            ruleType             = 'detection'
            check32BitOn64System = [bool](Get-SWPropertyValue $rule 'Check32BitOn64System')
            keyPath              = '{0}\{1}' -f (Get-SWPropertyValue $rule 'Hive'), (Get-SWPropertyValue $rule 'KeyPath')
            valueName            = $null
            operationType        = 'exists'
            operator             = 'notConfigured'
            comparisonValue      = $null
        }
        if ($isVersion) {
            $graphRule.valueName = Get-SWPropertyValue $rule 'ValueName'
            $graphRule.operationType = 'version'
            $graphRule.operator = 'greaterThanOrEqual'
            $graphRule.comparisonValue = Get-SWPropertyValue $rule 'Value'
        }
    }
    else {
        throw 'The package has no proven detection rule. Run Test-SWPackage until it passes.'
    }

    $name = [string](Get-SWPropertyValue $Metadata 'App.Name')
    $version = Get-SWRegisteredValue -Metadata $Metadata -Name 'Version'
    $vendor = Get-SWRegisteredValue -Metadata $Metadata -Name 'Publisher'
    $description = '{0} {1}' -f $name, $version
    if ($vendor) {
        $description += ' by ' + $vendor
    }
    $description += '. Packaged with PSAppDeployToolkit and tested by Silentwrap (install, detect, uninstall, detect gone).'

    return [ordered]@{
        '@odata.type'           = '#microsoft.graph.win32LobApp'
        displayName             = $name
        displayVersion          = $version
        publisher               = $vendor
        description             = $description
        fileName                = Get-SWPropertyValue $Metadata 'IntuneWin.FileName'
        setupFilePath           = 'Invoke-AppDeployToolkit.exe'
        installCommandLine      = Get-SWPropertyValue $Metadata 'Commands.Install'
        uninstallCommandLine    = Get-SWPropertyValue $Metadata 'Commands.Uninstall'
        applicableArchitectures = 'x64'
        installExperience       = [ordered]@{
            runAsAccount          = 'system'
            deviceRestartBehavior = 'basedOnReturnCode'
            maxRunTimeInMinutes   = 60
        }
        returnCodes             = @(
            [ordered]@{ returnCode = 0; type = 'success' }
            [ordered]@{ returnCode = 1707; type = 'success' }
            [ordered]@{ returnCode = 3010; type = 'softReboot' }
            [ordered]@{ returnCode = 1641; type = 'hardReboot' }
            [ordered]@{ returnCode = 1618; type = 'retry' }
        )
        rules                   = @($graphRule)
    }
}

function ConvertTo-SWMarkdownText {
    <#
    .SYNOPSIS
    Escapes untrusted text for a Markdown report.

    .DESCRIPTION
    Values from an installer (names, versions, marker text) could contain
    Markdown or HTML. Control characters become spaces, and the characters
    that Markdown or HTML would treat as markup are escaped with a backslash.

    .PARAMETER Value
    The text to escape.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [object]$Value
    )

    if ($null -eq $Value) {
        return ''
    }
    $text = [regex]::Replace([string]$Value, '[\p{Cc}\p{Zl}\p{Zp}]', ' ')
    return [regex]::Replace($text, '([\\`*_\[\]<>|#~!])', '\$1')
}

function ConvertTo-SWMarkdownCode {
    <#
    .SYNOPSIS
    Makes untrusted text safe inside a Markdown code span.

    .DESCRIPTION
    Markdown does not process backslash escapes inside `code`, so text there
    is not escaped. Instead, control characters become spaces and backticks,
    which would end the span, become single quotes.

    .PARAMETER Value
    The text to clean.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [object]$Value
    )

    if ($null -eq $Value) {
        return ''
    }
    return [regex]::Replace([string]$Value, '[\p{Cc}\p{Zl}\p{Zp}]', ' ').Replace('`', "'")
}

function Get-SWRegisteredValue {
    <#
    .SYNOPSIS
    Returns the app's version or publisher, preferring what it registered during the test.

    .DESCRIPTION
    After a passed test, silentwrap.json has App.Registered with the
    DisplayVersion and Publisher the app wrote to Add or Remove Programs.
    Those are preferred over the values from the installer's own metadata,
    which can differ.

    .PARAMETER Metadata
    The content of silentwrap.json.

    .PARAMETER Name
    Version or Publisher.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [object]$Metadata,

        [Parameter(Mandatory)]
        [ValidateSet('Version', 'Publisher')]
        [string]$Name
    )

    $registeredName = 'DisplayVersion'
    $installerName = 'Version'
    if ($Name -eq 'Publisher') {
        $registeredName = 'Publisher'
        $installerName = 'Vendor'
    }
    $registered = [string](Get-SWPropertyValue $Metadata "App.Registered.$registeredName")
    if ($registered.Trim()) {
        return $registered.Trim()
    }
    return [string](Get-SWPropertyValue $Metadata "App.$installerName")
}
