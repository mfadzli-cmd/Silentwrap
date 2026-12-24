//! The script that creates the application in SCCM (Configuration Manager).
//!
//! It is PowerShell because Configuration Manager's own commands are. It runs on
//! the admin's PC, never on the PCs being patched.

use crate::catalog::{App, Check};
use crate::commands::crlf;
use crate::package::{Audience, INSTALL, UNINSTALL};

pub fn script(app: &App, audience: Audience) -> String {
    let name = quote(&app.name);
    let requirement = match audience {
        Audience::Everyone => String::new(),
        Audience::AlreadyInstalled => format!(
            "
    # Only PCs that already have it.
    $conditionName = {condition}
    $condition = Get-CMGlobalCondition -Name $conditionName
    if (-not $condition) {{
        $condition = {new_condition}
    }}
    $deployment.AddRequirement = New-CMRequirementRuleExistential -InputObject $condition -Existential $true
",
            new_condition = condition(&app.is_present()),
            condition = quote(&format!("Silentwrap: {} is installed", app.name)),
        ),
    };

    crlf(&format!(
        "# Creates {plain_name} {version} in SCCM. Made by Silentwrap.
#
# 1. Copy the Source folder to a file share that SCCM can read.
# 2. Run this in the Configuration Manager console's PowerShell:
#    .\\Create-Application.ps1 -SiteCode ABC -ContentLocation \\\\server\\share\\{package}
#
# It creates the application and nothing else. You distribute and deploy it.
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$SiteCode,

    # The network path of the copied Source folder.
    [Parameter(Mandatory)]
    [string]$ContentLocation
)

$ErrorActionPreference = 'Stop'
# Not Test-Path: on the SCCM drive it can't see network paths.
if (-not [System.IO.File]::Exists([System.IO.Path]::Combine($ContentLocation, '{INSTALL}'))) {{
    throw \"$ContentLocation doesn't have {INSTALL}. Copy the Source folder there first.\"
}}

Push-Location \"${{SiteCode}}:\"
try {{
    $applicationName = {application}
    if (Get-CMApplication -Name $applicationName -Fast) {{
        throw \"SCCM already has an application called '$applicationName'.\"
    }}

    $deployment = @{{
        ApplicationName          = $applicationName
        DeploymentTypeName       = 'Install'
        ContentLocation          = $ContentLocation
        InstallCommand           = '{INSTALL}'
        UninstallCommand         = '{UNINSTALL}'
        InstallationBehaviorType = 'InstallForSystem'
        LogonRequirementType     = 'WhetherOrNotUserLoggedOn'
        AddDetectionClause       = {detection}
    }}
{requirement}
    New-CMApplication -Name $applicationName -LocalizedName {name} -Publisher {publisher} -SoftwareVersion {quoted_version} | Out-Null
    Add-CMScriptDeploymentType @deployment | Out-Null
    Write-Output \"Created '$applicationName'.\"
}}
finally {{
    Pop-Location
}}
",
        plain_name = app.name,
        version = app.version,
        package = app.package_name(),
        application = quote(&format!("{} {}", app.name, app.version)),
        detection = detection(app),
        quoted_version = quote(&app.version),
        publisher = quote(&app.publisher),
    ))
}

// -Is64Bit makes Configuration Manager look in the 64-bit places.

fn detection(app: &App) -> String {
    let at_least = format!(
        "-PropertyType Version -Value -ExpressionOperator GreaterEquals -ExpectedValue {}",
        quote(app.detect_version())
    );
    match app.is_patched() {
        Check::KeyExists(key) => format!(
            "New-CMDetectionClauseRegistryKey -Hive LocalMachine -Is64Bit -KeyName {} -Existence",
            quote(&key)
        ),
        Check::KeyVersion(key, value) => format!(
            "New-CMDetectionClauseRegistryKeyValue -Hive LocalMachine -Is64Bit -KeyName {} -ValueName {} {at_least}",
            quote(&key),
            quote(value)
        ),
        Check::FileExists(folder, name) => format!(
            "New-CMDetectionClauseFile -Is64Bit -Path {} -FileName {} -Existence",
            program_files(folder),
            quote(name)
        ),
        Check::FileVersion(folder, name) => format!(
            "New-CMDetectionClauseFile -Is64Bit -Path {} -FileName {} {at_least}",
            program_files(folder),
            quote(name)
        ),
    }
}

fn condition(check: &Check) -> String {
    match check {
        Check::KeyExists(key) | Check::KeyVersion(key, _) => format!(
            "New-CMGlobalConditionRegistryKey -Name $conditionName -RegistryHive LocalMachine -KeyName {} -Is64Bit $true",
            quote(key)
        ),
        Check::FileExists(folder, name) | Check::FileVersion(folder, name) => format!(
            "New-CMGlobalConditionFile -Name $conditionName -Path {} -FileOrFolderName {} -Is64Bit $true",
            program_files(folder),
            quote(name)
        ),
    }
}

fn program_files(folder: &str) -> String {
    quote(&format!("%ProgramFiles%\\{folder}"))
}

fn quote(text: &str) -> String {
    format!("'{}'", text.replace('\'', "''"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::catalog::Catalog;

    #[test]
    fn only_patching_adds_a_requirement() {
        let app = &App::sample();
        let patch = script(app, Audience::AlreadyInstalled);
        assert!(patch.contains("AddRequirement"));
        assert!(!script(app, Audience::Everyone).contains("AddRequirement"));
        assert!(patch.contains("-ExpectedValue '8.9.9.1'"));
    }

    #[test]
    fn looks_for_files_and_products() {
        let catalog = Catalog::built_in();
        let zip = script(catalog.find("7-zip").unwrap(), Audience::AlreadyInstalled);
        assert!(zip.contains("New-CMDetectionClauseFile -Is64Bit -Path '%ProgramFiles%\\7-Zip' -FileName '7zFM.exe' -PropertyType Version"));
        assert!(zip.contains(
            "New-CMGlobalConditionFile -Name $conditionName -Path '%ProgramFiles%\\7-Zip'"
        ));
        let putty = script(catalog.find("putty").unwrap(), Audience::Everyone);
        assert!(putty.contains("New-CMDetectionClauseRegistryKey -Hive LocalMachine"));
    }

    #[test]
    fn quotes_cannot_end_a_string() {
        assert_eq!(quote("O'Brien"), "'O''Brien'");
    }
}
