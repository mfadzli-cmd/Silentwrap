//! The batch files that run on each PC. They are meant to be read by admins.
//!
//! Intune starts them from a 32-bit process, so they name the 64-bit Program
//! Files (`%ProgramW6432%`) and registry (`/reg:64`) explicitly.

use std::fmt::Write;

use crate::catalog::{App, AppOption, Check, Uninstall};

/// The install command line, with the installer's bare name.
pub fn install_line(app: &App, options: &[&AppOption]) -> String {
    line(app, options, "")
}

fn line(app: &App, options: &[&AppOption], folder: &str) -> String {
    let installer = format!("\"{folder}{}\"", app.installer.file_name);
    let mut line = if app.is_msi() {
        format!("msiexec /i {installer} /qn /norestart")
    } else {
        installer
    };
    let extra = options.iter().map(|option| &option.install_args);
    for args in [&app.install_args].into_iter().chain(extra) {
        if !args.is_empty() {
            line.push(' ');
            line.push_str(args);
        }
    }
    line
}

pub fn install_cmd(app: &App, options: &[&AppOption]) -> String {
    let mut after = String::new();
    for option in options {
        if let Some(file) = &option.file {
            let folder = format!("%ProgramData%\\{}", file.folder);
            let _ = write!(
                after,
                "if not exist \"{folder}\" mkdir \"{folder}\"
copy /y \"%~dp0{name}\" \"{folder}\\{name}\" >nul || exit /b 1
",
                name = file.name
            );
        }
        for name in &option.remove_shortcuts {
            let shortcut = format!("%Public%\\Desktop\\{name}");
            let _ = writeln!(after, "if exist \"{shortcut}\" del /q \"{shortcut}\"");
        }
    }
    // %~dp0 is the folder of the batch file.
    let line = line(app, options, "%~dp0");
    let name = format!("{} {}", app.name, app.version);
    crlf(&if after.is_empty() {
        format!(
            "@echo off
rem Installs {name}. Made by Silentwrap.
{line}
exit /b %errorlevel%
"
        )
    } else {
        format!(
            "@echo off
rem Installs {name}. Made by Silentwrap.
{line}
set code=%errorlevel%
rem 3010 and 1641 mean it worked, and Windows has to restart.
if not %code%==0 if not %code%==3010 if not %code%==1641 exit /b %code%
{after}exit /b %code%
"
        )
    })
}

pub fn uninstall_cmd(app: &App) -> String {
    let line = match &app.uninstall {
        Uninstall::Msi { msi_product } => format!("msiexec /x {msi_product} /qn /norestart"),
        Uninstall::Program { program, args } => format!("\"{program}\" {args}"),
    };
    // Inno Setup deletes its uninstaller last. If the app is installed again
    // before that, the new uninstaller is the one that goes.
    let (when_gone, finish) = match &app.uninstall {
        Uninstall::Msi { .. } => ("exit /b %code%", String::new()),
        Uninstall::Program { program, .. } => (
            "goto gone",
            format!(
                ":gone
rem Give the uninstaller up to 10 seconds to delete itself.
for /l %%i in (1,1,5) do if exist \"{program}\" ping -n 3 127.0.0.1 >nul
exit /b %code%
"
            ),
        ),
    };
    let gone = match app.is_installed() {
        Check::KeyExists(key) | Check::KeyVersion(key, _) => {
            format!("reg query \"HKLM\\{key}\" /reg:64 >nul 2>&1 || {when_gone}")
        }
        Check::FileExists(folder, name) | Check::FileVersion(folder, name) => {
            format!("if not exist \"%ProgramW6432%\\{folder}\\{name}\" {when_gone}")
        }
    };
    crlf(&format!(
        "@echo off
rem Uninstalls {name}. Made by Silentwrap.
{line}
set code=%errorlevel%
if not %code%==0 if not %code%==3010 if not %code%==1641 exit /b %code%
rem The uninstaller can finish in the background. Wait up to 2 minutes for it.
for /l %%i in (1,1,60) do (
    {gone}
    ping -n 3 127.0.0.1 >nul
)
echo {name} is still installed.
exit /b 1
{finish}",
        name = app.name,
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
        let catalog = Catalog::sample();
        let app = catalog.find("notepad-plus-plus").unwrap();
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
    fn msi_options_run_after_the_install_and_keep_its_exit_code() {
        let catalog = Catalog::sample();
        let app = catalog.find("winzip").unwrap();
        let options: Vec<_> = app.options.iter().collect();
        let cmd = install_cmd(app, &options);
        assert!(cmd.contains(
            "msiexec /i \"%~dp0winzip290-64.msi\" /qn /norestart ADDDESKTOPICON=0\r\nset code="
        ));
        assert!(
            cmd.contains("copy /y \"%~dp0WinZip.wzmul\" \"%ProgramData%\\WinZip\\WinZip.wzmul\"")
        );
        assert!(cmd.ends_with("exit /b %code%\r\n"));

        let app = catalog.find("vlc").unwrap();
        let options: Vec<_> = app.options.iter().collect();
        assert!(
            install_cmd(app, &options)
                .contains("del /q \"%Public%\\Desktop\\VLC media player.lnk\"")
        );
        assert!(uninstall_cmd(app).contains("msiexec /x {585C109D-"));
    }

    #[test]
    fn uninstall_waits_for_the_64_bit_registry_key() {
        let cmd = uninstall_cmd(&App::sample());
        assert!(cmd.contains("\"%ProgramW6432%\\Notepad++\\uninstall.exe\" /S\r\n"));
        assert!(cmd.contains("Uninstall\\Notepad++\" /reg:64"));
    }
}
