//! Makes the files for one app and one target.

use std::fmt::Write;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};

use crate::catalog::{App, AppOption};
use crate::{commands, download, intunewin, report, sccm};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Target {
    Intune,
    Sccm,
    Folder,
}

/// Which PCs should get the app.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub enum Audience {
    /// Only PCs that already have it, so it patches and never adds an app.
    #[default]
    AlreadyInstalled,
    Everyone,
}

/// What the admin chose for this app.
#[derive(Debug, Clone, Default)]
pub struct Choices {
    /// Ids from the app's options in the catalog.
    pub options: Vec<String>,
    pub audience: Audience,
}

pub const INSTALL: &str = "install.cmd";
pub const UNINSTALL: &str = "uninstall.cmd";

/// Makes the package in its own folder under `out`, and returns that folder.
/// Files from an earlier run with the same names are replaced.
pub fn make(
    app: &App,
    choices: &Choices,
    installer: &Path,
    target: Target,
    out: &Path,
) -> io::Result<PathBuf> {
    let options = chosen(app, choices)?;
    download::check_file(app, installer).map_err(io::Error::other)?;

    let name = app.package_name();
    let folder = out.join(&name);
    fs::create_dir_all(&folder)?;

    match target {
        Target::Folder => write_source(app, &options, installer, &folder)?,
        Target::Sccm => {
            let source = folder.join("Source");
            fs::create_dir_all(&source)?;
            write_source(app, &options, installer, &source)?;
            fs::write(
                folder.join("Create-Application.ps1"),
                sccm::script(app, choices.audience),
            )?;
        }
        Target::Intune => {
            let source = tempfile::tempdir()?;
            write_source(app, &options, installer, source.path())?;
            let file = format!("{name}.intunewin");
            intunewin::write(source.path(), INSTALL, &folder.join(&file))?;
            fs::write(
                folder.join("intune-settings.txt"),
                intune_settings(app, choices.audience),
            )?;
        }
    }
    fs::write(
        folder.join("report.html"),
        report::html(app, choices, &options),
    )?;
    Ok(folder)
}

/// The commands that `make` would write for these choices: install, then uninstall.
pub fn preview(app: &App, choices: &Choices) -> io::Result<(String, String)> {
    let options = chosen(app, choices)?;
    Ok((
        commands::install_cmd(app, &options),
        commands::uninstall_cmd(app),
    ))
}

fn chosen<'a>(app: &'a App, choices: &Choices) -> io::Result<Vec<&'a AppOption>> {
    if let Some(unknown) = choices
        .options
        .iter()
        .find(|id| !app.options.iter().any(|o| o.id == **id))
    {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            format!("{} has no option called '{unknown}'", app.name),
        ));
    }
    Ok(app
        .options
        .iter()
        .filter(|o| choices.options.contains(&o.id))
        .collect())
}

fn write_source(
    app: &App,
    options: &[&AppOption],
    installer: &Path,
    folder: &Path,
) -> io::Result<()> {
    let target = folder.join(&app.installer.file_name);
    // Copying a file onto itself would empty it.
    if fs::canonicalize(installer)? != fs::canonicalize(&target).unwrap_or_default() {
        fs::copy(installer, &target)?;
    }
    fs::write(folder.join(INSTALL), commands::install_cmd(app, options))?;
    fs::write(folder.join(UNINSTALL), commands::uninstall_cmd(app))
}

/// Some of the values to copy into Intune, with the names Intune's own pages use.
pub struct Section {
    pub title: String,
    pub rows: Vec<(&'static str, String)>,
}

/// Everything to fill in when adding this app's package to Intune.
pub fn intune_values(app: &App, audience: Audience) -> Vec<Section> {
    let key = format!("HKEY_LOCAL_MACHINE\\{}", app.registry.key);
    let not_32_bit = (
        "Associated with a 32-bit app on 64-bit clients",
        "No".into(),
    );
    let mut sections = vec![
        Section {
            title: "App".into(),
            rows: vec![
                (
                    "App package file",
                    format!("{}.intunewin", app.package_name()),
                ),
                ("Name", app.name.clone()),
                ("Publisher", app.publisher.clone()),
                ("App version", app.version.clone()),
                ("Install command", INSTALL.into()),
                ("Uninstall command", UNINSTALL.into()),
                ("Install behavior", "System".into()),
                ("Operating system architecture", "x64".into()),
            ],
        },
        Section {
            title: "Detection rule".into(),
            rows: vec![
                ("Rule type", "Registry".into()),
                ("Key path", key.clone()),
                ("Value name", app.registry.version_value.clone()),
                ("Detection method", "Version comparison".into()),
                ("Operator", "Greater than or equal to".into()),
                ("Value", app.version.clone()),
                not_32_bit.clone(),
            ],
        },
    ];
    if audience == Audience::AlreadyInstalled {
        sections.push(Section {
            title: format!("Requirement rule (only PCs that already have {})", app.name),
            rows: vec![
                ("Requirement type", "Registry".into()),
                ("Key path", key),
                ("Value name", "(leave empty)".into()),
                ("Registry key requirement", "Key exists".into()),
                not_32_bit,
            ],
        });
    }
    sections
}

fn intune_settings(app: &App, audience: Audience) -> String {
    let mut text = format!(
        "{} {}: settings for Intune
Add a Windows app (Win32), choose the package file, then copy these values.
",
        app.name, app.version
    );
    for section in intune_values(app, audience) {
        let _ = writeln!(text, "\n{}", section.title);
        for (label, value) in section.rows {
            let _ = writeln!(text, "  {:<32}{value}", format!("{label}:"));
        }
    }
    if audience == Audience::Everyone {
        let _ = writeln!(
            text,
            "\nNo requirement rule: every PC you assign this to gets {}.",
            app.name
        );
    }
    commands::crlf(&text)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::catalog::Catalog;
    use sha2::{Digest, Sha256};

    fn setup() -> (App, tempfile::TempDir, PathBuf) {
        let mut app = Catalog::built_in().apps.remove(0);
        app.installer.sha256 = Sha256::digest(b"exe")
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect();
        let dir = tempfile::tempdir().unwrap();
        let installer = dir.path().join("download.exe");
        fs::write(&installer, b"exe").unwrap();
        (app, dir, installer)
    }

    fn names(folder: &Path) -> Vec<String> {
        let mut names: Vec<_> = folder
            .read_dir()
            .unwrap()
            .map(|e| e.unwrap().file_name().into_string().unwrap())
            .collect();
        names.sort();
        names
    }

    #[test]
    fn each_target_gets_its_files() {
        let (app, dir, installer) = setup();
        let exe = app.installer.file_name.as_str();
        let make = |target, out: &str| {
            make(
                &app,
                &Choices::default(),
                &installer,
                target,
                &dir.path().join(out),
            )
            .unwrap()
        };

        let folder = make(Target::Folder, "folder");
        assert_eq!(names(&folder), [INSTALL, exe, "report.html", UNINSTALL]);

        let sccm = make(Target::Sccm, "sccm");
        assert_eq!(
            names(&sccm),
            ["Create-Application.ps1", "Source", "report.html"]
        );
        assert_eq!(names(&sccm.join("Source")), [INSTALL, exe, UNINSTALL]);

        let intune = make(Target::Intune, "intune");
        assert_eq!(
            names(&intune),
            [
                "Notepad++_8.9.9.1.intunewin",
                "intune-settings.txt",
                "report.html"
            ]
        );
        let unpacked = dir.path().join("unpacked");
        intunewin::extract(&intune.join("Notepad++_8.9.9.1.intunewin"), &unpacked).unwrap();
        assert_eq!(names(&unpacked), [INSTALL, exe, UNINSTALL]);
    }

    #[test]
    fn a_wrong_installer_makes_nothing() {
        let (app, dir, installer) = setup();
        fs::write(&installer, b"other").unwrap();
        let out = dir.path().join("out");
        assert!(make(&app, &Choices::default(), &installer, Target::Folder, &out).is_err());
        assert!(!out.exists());
    }

    #[test]
    fn choices_reach_the_files() {
        let (app, dir, installer) = setup();
        let choices = Choices {
            options: vec!["no-updater".into()],
            audience: Audience::Everyone,
        };
        let out = dir.path();
        let folder = make(&app, &choices, &installer, Target::Folder, out).unwrap();
        assert!(
            fs::read_to_string(folder.join(INSTALL))
                .unwrap()
                .contains("/S /noUpdater")
        );
        let report = fs::read_to_string(folder.join("report.html")).unwrap();
        assert!(report.contains("your own choices"));

        let settings = intune_settings(&app, Audience::Everyone);
        assert!(!settings.contains("Key exists"));
        assert!(intune_settings(&app, Audience::AlreadyInstalled).contains("Key exists"));

        let unknown = Choices {
            options: vec!["nope".into()],
            ..Choices::default()
        };
        assert!(make(&app, &unknown, &installer, Target::Folder, out).is_err());
    }

    #[test]
    fn the_installer_may_already_be_in_the_package_folder() {
        let (app, dir, installer) = setup();
        let choices = Choices::default();
        let folder = make(&app, &choices, &installer, Target::Folder, dir.path()).unwrap();
        let inside = folder.join(&app.installer.file_name);
        make(&app, &choices, &inside, Target::Folder, dir.path()).unwrap();
        assert_eq!(fs::read(inside).unwrap(), b"exe");
    }
}
