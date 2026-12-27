//! Makes the files for one app and one target.

use std::collections::BTreeMap;
use std::fmt::Write;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};

use crate::catalog::{App, AppOption, Check, check_extra_args};
use crate::download::{DownloadError, Problem};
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
    /// The admin's own file for each option that needs one, by the option's id.
    pub files: BTreeMap<String, PathBuf>,
    pub audience: Audience,
    /// For an admin's own installer: more settings for its command, such as a licence key.
    pub extra_args: String,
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
    let report = report::html(app, choices, &options);
    let app = &with_extra_args(app, choices)?;
    let files = own_files(&options, choices)?;
    match download::check_file(app, installer) {
        Err(DownloadError {
            problem: Problem::WrongFile(_),
            ..
        }) if app.is_own() => Err(io::Error::other(format!(
            "{} has changed since you added it. Add it again.",
            installer.display()
        ))),
        result => result.map_err(io::Error::other),
    }?;

    let name = app.package_name();
    let folder = out.join(&name);
    fs::create_dir_all(&folder)?;

    match target {
        Target::Folder => write_source(app, &options, &files, installer, &folder)?,
        Target::Sccm => {
            let source = folder.join("Source");
            fs::create_dir_all(&source)?;
            write_source(app, &options, &files, installer, &source)?;
            fs::write(
                folder.join("Create-Application.ps1"),
                sccm::script(app, choices.audience),
            )?;
        }
        Target::Intune => {
            let source = tempfile::tempdir()?;
            write_source(app, &options, &files, installer, source.path())?;
            let file = format!("{name}.intunewin");
            intunewin::write(source.path(), INSTALL, &folder.join(&file))?;
            fs::write(
                folder.join("intune-settings.txt"),
                intune_settings(app, choices.audience),
            )?;
        }
    }
    fs::write(folder.join("report.html"), report)?;
    Ok(folder)
}

/// The commands that `make` would write for these choices: install, then uninstall.
pub fn preview(app: &App, choices: &Choices) -> io::Result<(String, String)> {
    let options = chosen(app, choices)?;
    let app = &with_extra_args(app, choices)?;
    Ok((
        commands::install_cmd(app, &options),
        commands::uninstall_cmd(app),
    ))
}

fn with_extra_args(app: &App, choices: &Choices) -> io::Result<App> {
    let extra = choices.extra_args.trim();
    let mut app = app.clone();
    if extra.is_empty() {
        return Ok(app);
    }
    let invalid = |text: String| io::Error::new(io::ErrorKind::InvalidInput, text);
    if !app.is_own() {
        return Err(invalid(format!("{} has its own options", app.name)));
    }
    check_extra_args(extra).map_err(invalid)?;
    app.install_args = format!("{} {extra}", app.install_args).trim().to_owned();
    Ok(app)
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
    if choices.audience == Audience::AlreadyInstalled && !app.finds_older() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "This installer doesn't say how to find older versions of the app, so it can only go to every PC you assign.",
        ));
    }
    Ok(app
        .options
        .iter()
        .filter(|o| choices.options.contains(&o.id))
        .collect())
}

/// The admin's files, each with the name it gets in the package.
fn own_files<'a>(
    options: &[&'a AppOption],
    choices: &'a Choices,
) -> io::Result<Vec<(&'a str, &'a Path)>> {
    let mut files = Vec::new();
    for option in options {
        let Some(wanted) = &option.file else { continue };
        let invalid = |text| Err(io::Error::new(io::ErrorKind::InvalidInput, text));
        let Some(file) = choices.files.get(&option.id) else {
            return invalid(format!("'{}' needs a {}", option.label, wanted.label));
        };
        let extension = |path: &Path| path.extension().map(|e| e.to_ascii_lowercase());
        if extension(file) != extension(Path::new(&wanted.name)) {
            return invalid(format!(
                "{} isn't a {}, such as {}",
                file.display(),
                wanted.label,
                wanted.name
            ));
        }
        if !file.is_file() {
            return invalid(format!("{} isn't there", file.display()));
        }
        files.push((wanted.name.as_str(), file.as_path()));
    }
    Ok(files)
}

fn write_source(
    app: &App,
    options: &[&AppOption],
    files: &[(&str, &Path)],
    installer: &Path,
    folder: &Path,
) -> io::Result<()> {
    for (name, file) in [(app.installer.file_name.as_str(), installer)]
        .iter()
        .chain(files)
    {
        let target = folder.join(name);
        // Copying a file onto itself would empty it.
        if fs::canonicalize(file)? != fs::canonicalize(&target).unwrap_or_default() {
            fs::copy(file, &target)?;
        }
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
            rows: rule(app, &app.is_patched(), false),
        },
    ];
    if audience == Audience::AlreadyInstalled {
        sections.push(Section {
            title: format!("Requirement rule (only PCs that already have {})", app.name),
            rows: rule(app, &app.is_present(), true),
        });
    }
    sections
}

/// The rows that say where to look, then the rows that say what for.
fn rule(app: &App, check: &Check, is_requirement: bool) -> Vec<(&'static str, String)> {
    let kind = if is_requirement {
        "Requirement type"
    } else {
        "Rule type"
    };
    let mut rows = match check {
        Check::KeyExists(key) => vec![
            (kind, "Registry".into()),
            ("Key path", format!("HKEY_LOCAL_MACHINE\\{key}")),
            ("Value name", "(leave empty)".into()),
        ],
        Check::KeyVersion(key, value) => vec![
            (kind, "Registry".into()),
            ("Key path", format!("HKEY_LOCAL_MACHINE\\{key}")),
            ("Value name", (*value).to_owned()),
        ],
        Check::FileExists(folder, name) | Check::FileVersion(folder, name) => vec![
            (kind, "File".into()),
            // The 64-bit one, because the last row says No.
            ("Path", format!("%ProgramFiles%\\{folder}")),
            ("File or folder", (*name).to_owned()),
        ],
    };
    let method = match check {
        Check::KeyExists(_) => "Key exists",
        Check::KeyVersion(..) => "Version comparison",
        Check::FileExists(..) => "File or folder exists",
        Check::FileVersion(..) => "String (version)",
    };
    let method_label = match (is_requirement, check) {
        (false, _) => "Detection method",
        (true, Check::KeyExists(_) | Check::KeyVersion(..)) => "Registry key requirement",
        (true, _) => "Property",
    };
    rows.push((method_label, method.into()));
    if let Check::KeyVersion(..) | Check::FileVersion(..) = check {
        rows.push(("Operator", "Greater than or equal to".into()));
        rows.push(("Value", app.detect_version().to_owned()));
    }
    rows.push((
        "Associated with a 32-bit app on 64-bit clients",
        "No".into(),
    ));
    rows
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
        let mut app = App::sample();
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
            ..Choices::default()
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
    fn a_licence_file_goes_into_the_package() {
        let (mut app, dir, installer) = setup();
        app.options = Catalog::sample().find("winzip").unwrap().options.clone();
        let make = |file: Option<&str>| {
            let mut choices = Choices {
                options: vec!["licence".into()],
                ..Choices::default()
            };
            if let Some(name) = file {
                let path = dir.path().join(name);
                fs::write(&path, b"licence").unwrap();
                choices.files.insert("licence".into(), path);
            }
            make(&app, &choices, &installer, Target::Folder, dir.path())
        };
        assert!(
            make(None)
                .unwrap_err()
                .to_string()
                .contains("needs a WinZip licence")
        );
        assert!(make(Some("licence.txt")).is_err());
        let folder = make(Some("ours.WZMUL")).unwrap();
        assert_eq!(fs::read(folder.join("WinZip.wzmul")).unwrap(), b"licence");
    }

    #[test]
    fn intune_gets_the_rules_for_each_kind_of_detection() {
        let catalog = Catalog::sample();
        let settings = |id| {
            let text = intune_settings(catalog.find(id).unwrap(), Audience::AlreadyInstalled);
            text.split_whitespace().collect::<Vec<_>>().join(" ")
        };
        let zip = settings("7-zip");
        assert!(zip.contains("Path: %ProgramFiles%\\7-Zip File or folder: 7zFM.exe Detection method: String (version) Operator: Greater than or equal to Value: 26.6"));
        assert!(zip.contains("Property: File or folder exists"));
        let putty = settings("putty");
        assert!(putty.contains("Uninstall\\{3B0346D3-155D-43E5-9561-B9BE51CF2EB6} Value name: (leave empty) Detection method: Key exists"));
        assert!(putty.contains("Path: %ProgramFiles%\\PuTTY File or folder: putty.exe Property"));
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
