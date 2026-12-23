//! The batch files that run on each PC. They are meant to be read by admins.
//!
//! Intune starts them from a 32-bit process, so they name the 64-bit Program
//! Files (`%ProgramW6432%`) and registry (`/reg:64`) explicitly.

use crate::catalog::{App, AppOption};

/// The install command line, without the folder of the installer.
pub fn install_line(app: &App, options: &[&AppOption]) -> String {
    let mut line = format!("\"{}\" {}", app.installer.file_name, app.install_args);
    for option in options {
        line.push(' ');
        line.push_str(&option.install_args);
    }
    line
}

pub fn install_cmd(app: &App, options: &[&AppOption]) -> String {
    // The line starts with a quote; %~dp0 (this file's folder) goes inside it.
    let line = install_line(app, options).replacen('"', "\"%~dp0", 1);
    crlf(&format!(
        "@echo off
rem Installs {name} {version}. Made by Silentwrap.
{line}
exit /b %errorlevel%
",
        name = app.name,
        version = app.version,
    ))
}

pub fn uninstall_cmd(app: &App) -> String {
    crlf(&format!(
        "@echo off
rem Uninstalls {name}. Made by Silentwrap.
\"{program}\" {args}
if errorlevel 1 exit /b %errorlevel%
rem The uninstaller can finish in the background. Wait up to 2 minutes for it.
for /l %%i in (1,1,60) do (
    reg query \"HKLM\\{key}\" /reg:64 >nul 2>&1 || exit /b 0
    ping -n 3 127.0.0.1 >nul
)
echo {name} is still installed.
exit /b 1
",
        name = app.name,
        program = app.uninstall.program,
        args = app.uninstall.args,
        key = app.registry.key,
    ))
}

pub(crate) fn crlf(text: &str) -> String {
    text.replace('\n', "\r\n")
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::catalog::Catalog;

    #[test]
    fn install_runs_the_installer_next_to_the_batch_file() {
        let catalog = Catalog::built_in();
        let app = &catalog.apps[0];
        let options: Vec<_> = app.options.iter().take(1).collect();
        assert_eq!(
            install_cmd(app, &options),
            "@echo off\r\n\
             rem Installs Notepad++ 8.9.9.1. Made by Silentwrap.\r\n\
             \"%~dp0npp.8.9.9.1.Installer.x64.exe\" /S /noUpdater\r\n\
             exit /b %errorlevel%\r\n"
        );
    }

    #[test]
    fn uninstall_waits_for_the_64_bit_registry_key() {
        let cmd = uninstall_cmd(&Catalog::built_in().apps[0]);
        assert!(cmd.contains("\"%ProgramW6432%\\Notepad++\\uninstall.exe\" /S\r\n"));
        assert!(cmd.contains("Uninstall\\Notepad++\" /reg:64"));
    }
}
