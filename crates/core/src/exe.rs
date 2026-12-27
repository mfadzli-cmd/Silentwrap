//! Reads an .exe installer that the admin brings.
//!
//! Unlike an .msi, an .exe doesn't say how to find or uninstall its app. That
//! is in the registry once the app is installed, so the admin installs it on
//! their own PC first and points at the app.

use std::io::Read;
use std::path::{Path, PathBuf};
use std::{env, fs, io};

use serde::{Deserialize, Serialize};

use crate::catalog::{App, Detect, Installer, Uninstall, tidy};
use crate::download;
use crate::own::{Own, short_name};

/// The tool that an installer was made with, which decides its silent switches.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Burn,
    Inno,
    Nsis,
    Unknown,
}

impl Kind {
    /// The switches that the tool documents.
    pub fn switches(self) -> Option<&'static str> {
        match self {
            Self::Burn => Some("/quiet /norestart"),
            Self::Inno => Some("/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /ALLUSERS"),
            Self::Nsis => Some("/S"),
            Self::Unknown => None,
        }
    }
}

#[derive(Debug, Clone)]
pub struct Exe {
    pub file: PathBuf,
    pub kind: Kind,
    /// The versions it gives itself: of the file, then of the product.
    versions: Vec<[u16; 4]>,
}

/// An app on this PC, from its uninstall key.
#[derive(Debug, Clone, Default, Serialize)]
pub struct Installed {
    /// Under `HKEY_LOCAL_MACHINE`, in the 64-bit view.
    pub key: String,
    pub name: String,
    pub version: String,
    pub publisher: String,
    #[serde(skip)]
    uninstall: String,
    #[serde(skip)]
    quiet_uninstall: String,
    /// The key that any version of it has, if Windows Installer installed it.
    #[serde(skip)]
    family_key: Option<String>,
}

/// Where the marks of the installer tools are. What follows can be other
/// installers that this one brings along.
const START: u64 = 8 * 1024 * 1024;

pub fn open(file: &Path) -> Result<Exe, String> {
    let mut start = Vec::new();
    fs::File::open(file)
        .and_then(|f| f.take(START).read_to_end(&mut start))
        .map_err(|e| unreadable(file, &e))?;
    if !start.starts_with(b"MZ") {
        return Err("This doesn't look like a working .exe file.".into());
    }
    let has = |mark: &[u8]| find(&start, mark).is_some();
    let kind = if find(&start[..start.len().min(4096)], b".wixburn").is_some() {
        Kind::Burn
    } else if has(b"Inno Setup Setup Data (") || has(b"JR.Inno.Setup") {
        Kind::Inno
    } else if has(b"\xEF\xBE\xAD\xDENullsoftInst") || has(b"Nullsoft.NSIS.exehead") {
        Kind::Nsis
    } else {
        Kind::Unknown
    };
    Ok(Exe {
        file: file.to_owned(),
        kind,
        versions: versions(&start),
    })
}

/// What the admin fills in when Silentwrap doesn't know the installer.
#[derive(Debug, Clone, Default, Deserialize)]
pub struct Switches {
    pub install: String,
    /// Not needed when Windows has a silent uninstall command for the app.
    pub uninstall: String,
}

/// Works out the rest from the app that this installer put on this PC.
/// Without `switches`, uses the ones that its tool documents.
pub fn read(exe: &Exe, installed: &Installed, switches: &Switches) -> Result<Own, String> {
    let install_args = match switches.install.trim() {
        "" => exe.kind.switches().ok_or("Silentwrap doesn't recognise this installer. Fill in the switches that make it silent, from the vendor's guide.")?,
        switches => switches,
    };
    let folders = ["ProgramW6432", "ProgramFiles(x86)", "ProgramData"]
        .map(|name| (name, env::var(name).unwrap_or_default()));
    let uninstall = uninstall(exe.kind, installed, switches.uninstall.trim(), &folders)?;
    // Where the key is a new one in every version, it can't show an older one.
    let new_key_each_time = exe.kind == Kind::Burn
        || matches!(uninstall, Uninstall::Msi { .. })
        || installed.key.contains(&installed.version);
    let detect = if new_key_each_time {
        Detect::Product {
            key: installed.key.clone(),
            family_key: installed.family_key.clone(),
            by_version: true,
        }
    } else {
        Detect::Registry {
            key: installed.key.clone(),
            version_value: "DisplayVersion".into(),
        }
    };
    let file_name = exe.file.file_name().unwrap_or_default().to_string_lossy();
    let sha256 = download::sha256(&exe.file).map_err(|e| unreadable(&exe.file, &e))?;
    let app = App {
        id: format!("own-{}", &sha256[..16]),
        name: tidy(&installed.name)
            .map(|name| short_name(&name, &installed.version))
            .ok_or("The app you picked has no name that Silentwrap can use.")?,
        publisher: tidy(&installed.publisher).unwrap_or_else(|| "Unknown".into()),
        version: installed.version.clone(),
        tested: String::new(),
        installer: Installer {
            url: String::new(),
            file_name: tidy(&file_name).unwrap_or_else(|| "installer.exe".into()),
            sha256,
            hosts: Vec::new(),
            mirrors: false,
            newest_only: false,
        },
        install_args: install_args.to_owned(),
        uninstall,
        detect,
        detect_version: None,
        options: Vec::new(),
    };
    app.check_package()
        .map_err(|e| format!("Silentwrap can't use this installer: {e}"))?;
    Ok(Own {
        app,
        file: exe.file.clone(),
        note: exe.doubt(&installed.version),
    })
}

impl Exe {
    /// Picking an app that is older than the installer would make packages that
    /// never update anything.
    fn doubt(&self, installed: &str) -> Option<String> {
        let numbers: Vec<u16> = installed.split('.').map_while(|n| n.parse().ok()).collect();
        if self.versions.iter().any(|own| own.starts_with(&numbers)) {
            return None;
        }
        Some(match self.versions.last() {
            Some(own) => format!(
                "The installer calls itself version {}, but the app on this PC is {installed}. If this PC has another version, run the installer here and add it again. If not, this is fine.",
                own.map(|n| n.to_string()).join(".")
            ),
            None => format!(
                "The installer doesn't say its version. Make sure that it installs {installed}, the version on this PC."
            ),
        })
    }
}

/// The apps that are installed on this PC for everyone, by name. Those that
/// share words with the installer's file name come first.
pub fn installed(exe: &Exe) -> Vec<Installed> {
    let mut apps = registry();
    let file_name = exe.file.file_stem().unwrap_or_default().to_string_lossy();
    apps.sort_by_cached_key(|app| {
        (
            std::cmp::Reverse(likeness(&file_name, &app.name)),
            app.name.to_lowercase(),
        )
    });
    apps
}

/// How many letters of the app's name are in the file name, by whole words.
fn likeness(file_name: &str, app: &str) -> usize {
    let file_name = file_name.to_lowercase();
    app.to_lowercase()
        .split(|c: char| !c.is_alphabetic())
        .filter(|word| word.len() > 2 && file_name.contains(word))
        .map(str::len)
        .sum()
}

#[cfg(windows)]
fn registry() -> Vec<Installed> {
    use crate::own::packed;
    use windows_registry::LOCAL_MACHINE;

    const FAMILIES: &str = "SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Installer\\UpgradeCodes";
    let names = |path: &str| {
        let key = LOCAL_MACHINE.open(path);
        key.and_then(|key| Ok(key.keys()?.collect::<Vec<_>>()))
            .unwrap_or_default()
    };
    let families = names(FAMILIES);
    let family = |product: &str| {
        let product = packed(product)?;
        let paths = families.iter().map(|code| format!("{FAMILIES}\\{code}"));
        paths.into_iter().find(|path| {
            LOCAL_MACHINE
                .open(path)
                .is_ok_and(|key| key.get_type(&product).is_ok())
        })
    };
    let mut apps = Vec::new();
    for view in ["", "WOW6432Node\\"] {
        let root = format!("SOFTWARE\\{view}Microsoft\\Windows\\CurrentVersion\\Uninstall");
        for name in names(&root) {
            let path = format!("{root}\\{name}");
            let Ok(key) = LOCAL_MACHINE.open(&path) else {
                continue;
            };
            let text = |value| key.get_string(value).unwrap_or_default();
            let app = Installed {
                name: text("DisplayName"),
                version: text("DisplayVersion"),
                publisher: text("Publisher"),
                uninstall: text("UninstallString"),
                quiet_uninstall: text("QuietUninstallString"),
                family_key: family(&name),
                key: path,
            };
            // Windows hides these from its own list of apps too.
            let hidden = key.get_u32("SystemComponent").is_ok_and(|n| n == 1);
            if !hidden && !app.name.is_empty() && !app.version.is_empty() {
                apps.push(app);
            }
        }
    }
    apps
}

#[cfg(not(windows))]
fn registry() -> Vec<Installed> {
    Vec::new()
}

fn uninstall(
    kind: Kind,
    installed: &Installed,
    switches: &str,
    folders: &[(&str, String)],
) -> Result<Uninstall, String> {
    const NOT_SILENT: &str = "Windows doesn't know how to uninstall this app silently. Fill in the uninstall switches too, from the vendor's guide.";
    let command = installed.uninstall.trim();
    if command.to_ascii_lowercase().contains("msiexec")
        && let Some(open) = command.find('{')
        && let Some(product) = command.get(open..open + 38)
    {
        return Ok(Uninstall::Msi {
            msi_product: product.to_ascii_uppercase(),
        });
    }
    let command = match kind {
        Kind::Unknown if switches.is_empty() => &installed.quiet_uninstall,
        _ => command,
    };
    let (program, own_args) = split(command).ok_or(NOT_SILENT)?;
    if program.to_ascii_lowercase().contains("\\users\\") {
        return Err("This app was installed for one account only. Install it for everyone on this PC, then add it again.".into());
    }
    let args = match kind {
        _ if !switches.is_empty() => format!("{own_args} {switches}").trim().to_owned(),
        Kind::Burn => "/uninstall /quiet /norestart".to_owned(),
        Kind::Inno => "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART".to_owned(),
        Kind::Nsis if !own_args.split(' ').any(|arg| arg == "/S") => {
            format!("{own_args} /S").trim().to_owned()
        }
        Kind::Nsis | Kind::Unknown => own_args.to_owned(),
    };
    Ok(Uninstall::Program {
        program: anywhere(program, folders),
        args,
    })
}

/// A command's program, and the rest. The program often has spaces and no quotes.
fn split(command: &str) -> Option<(&str, &str)> {
    let command = command.trim();
    let (program, args) = match command.strip_prefix('"') {
        Some(rest) => rest.split_once('"')?,
        None => {
            let end = command.to_ascii_lowercase().find(".exe")? + ".exe".len();
            command.split_at(end)
        }
    };
    Some((program, args.trim()))
}

/// The path with a variable for these folders, because they can be on another
/// drive on another PC.
fn anywhere(program: &str, folders: &[(&str, String)]) -> String {
    for (name, folder) in folders {
        if let Some(start) = program.get(..folder.len())
            && !folder.is_empty()
            && start.eq_ignore_ascii_case(folder)
            && program[folder.len()..].starts_with('\\')
        {
            return format!("%{name}%{}", &program[folder.len()..]);
        }
    }
    program.to_owned()
}

/// From the version resource. Leaves out 0.0.0.0, which means nobody filled it in.
fn versions(start: &[u8]) -> Vec<[u16; 4]> {
    let name: Vec<u8> = "VS_VERSION_INFO"
        .encode_utf16()
        .flat_map(u16::to_le_bytes)
        .collect();
    let numbers = find(start, &name).and_then(|name| {
        let signature = find(&start[name..], &[0xBD, 0x04, 0xEF, 0xFE])?;
        Some(name + signature)
    });
    let Some(at) = numbers else {
        return Vec::new();
    };
    let version = |at: usize| {
        let part = |i: usize| {
            Some(u16::from_le_bytes([
                *start.get(at + i)?,
                *start.get(at + i + 1)?,
            ]))
        };
        // Each half has its low word first.
        Some([part(2)?, part(0)?, part(6)?, part(4)?])
    };
    [version(at + 8), version(at + 16)]
        .into_iter()
        .flatten()
        .filter(|v| *v != [0; 4])
        .collect()
}

fn find(bytes: &[u8], mark: &[u8]) -> Option<usize> {
    bytes.windows(mark.len()).position(|w| w == mark)
}

fn unreadable(file: &Path, error: &io::Error) -> String {
    format!("{} couldn't be read: {error}", file.display())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::catalog::Check;
    use crate::commands;

    const UNINSTALL: &str = "SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall";

    fn exe(mark: &[u8], version: [u16; 4]) -> (tempfile::TempDir, Exe) {
        let folder = tempfile::tempdir().unwrap();
        let file = folder.path().join("Tool-Setup.exe");
        let [a, b, c, d] = version;
        let mut bytes = b"MZ....".to_vec();
        bytes.extend(mark);
        bytes.extend("VS_VERSION_INFO".encode_utf16().flat_map(u16::to_le_bytes));
        bytes.extend([0, 0, 0, 0, 0xBD, 0x04, 0xEF, 0xFE, 0, 0, 1, 0]);
        for _ in 0..2 {
            for part in [b, a, d, c] {
                bytes.extend(part.to_le_bytes());
            }
        }
        fs::write(&file, bytes).unwrap();
        let exe = open(&file).unwrap();
        (folder, exe)
    }

    fn app(key: &str, uninstall: &str) -> Installed {
        Installed {
            key: format!("{UNINSTALL}\\{key}"),
            name: "Tool 3.2 (x64)".into(),
            version: "3.2".into(),
            publisher: "Söhne".into(),
            uninstall: uninstall.into(),
            ..Installed::default()
        }
    }

    fn with(install: &str, uninstall: &str) -> Switches {
        Switches {
            install: install.into(),
            uninstall: uninstall.into(),
        }
    }

    #[test]
    fn an_inno_setup_installer_is_found_whatever_its_version() {
        let (_folder, exe) = exe(b"JR.Inno.Setup", [3, 2, 0, 9]);
        let installed = app("Tool_is1", "\"C:\\Program Files\\Tool\\unins000.exe\"");
        let own = read(&exe, &installed, &Switches::default()).unwrap();
        assert_eq!((own.app.name.as_str(), own.note), ("Tool", None));
        assert!(own.app.is_own() && own.app.finds_older());
        assert!(
            matches!(own.app.is_patched(), Check::KeyVersion(k, "DisplayVersion") if k.ends_with("Tool_is1"))
        );
        assert_eq!(
            commands::install_line(&own.app, &[]),
            "\"Tool-Setup.exe\" /VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /ALLUSERS"
        );
        assert!(
            commands::uninstall_cmd(&own.app)
                .contains("unins000.exe\" /VERYSILENT /SUPPRESSMSGBOXES /NORESTART\r\n")
        );
    }

    #[test]
    fn a_key_with_the_version_cannot_show_older_ones() {
        let (_folder, nsis) = exe(b"Nullsoft.NSIS.exehead", [3, 2, 0, 0]);
        let own = read(
            &nsis,
            &app("Tool 3.2", "C:\\Tool\\un.exe"),
            &Switches::default(),
        )
        .unwrap();
        assert!(!own.app.finds_older());
        let (_folder, burn) = exe(b".wixburn", [3, 2, 0, 0]);
        let own = read(
            &burn,
            &app("{1}", "\"C:\\x\\setup.exe\" /modify"),
            &Switches::default(),
        )
        .unwrap();
        assert!(!own.app.finds_older());
        assert!(commands::uninstall_cmd(&own.app).contains("\" /uninstall /quiet /norestart\r\n"));
    }

    #[test]
    fn an_unknown_installer_needs_switches_and_a_silent_uninstall() {
        let (_folder, exe) = exe(b"", [3, 2, 0, 0]);
        let mut installed = app("Tool", "C:\\Tool\\un.exe");
        assert!(
            read(&exe, &installed, &Switches::default())
                .unwrap_err()
                .contains("switches")
        );
        assert!(
            read(&exe, &installed, &with("/s", ""))
                .unwrap_err()
                .contains("uninstall")
        );
        let own = read(&exe, &installed, &with("/s", "/q")).unwrap();
        assert!(commands::uninstall_cmd(&own.app).contains("\"C:\\Tool\\un.exe\" /q\r\n"));
        installed.quiet_uninstall = "C:\\Tool\\un.exe -q".into();
        let own = read(&exe, &installed, &with("/s", "")).unwrap();
        assert!(commands::uninstall_cmd(&own.app).contains("\"C:\\Tool\\un.exe\" -q\r\n"));
        assert!(read(&exe, &installed, &with("/s & calc", "")).is_err());
    }

    #[test]
    fn an_exe_around_an_msi_is_uninstalled_by_windows_installer() {
        let product = "{3BB9EA8C-8ED1-32BE-B987-81824D84FA03}";
        let mut installed = app(product, &format!("MsiExec.exe /I{product}"));
        installed.family_key = Some("SOFTWARE\\Family".into());
        let own = read(&exe(b"", [3, 2, 0, 0]).1, &installed, &with("/s", "")).unwrap();
        assert!(commands::uninstall_cmd(&own.app).contains(&format!("msiexec /x {product} /qn")));
        assert!(matches!(own.app.is_present(), Check::KeyExists(k) if k == "SOFTWARE\\Family"));
        assert!(matches!(own.app.is_patched(), Check::KeyVersion(k, _) if k.ends_with(product)));
    }

    #[test]
    fn warns_when_this_pc_may_have_another_version() {
        let installed = app("Tool", "C:\\Tool\\un.exe");
        let note = |version| {
            let (_folder, exe) = exe(b"Nullsoft.NSIS.exehead", version);
            read(&exe, &installed, &Switches::default()).unwrap().note
        };
        assert_eq!(note([3, 2, 1, 0]), None);
        assert!(note([3, 3, 0, 0]).unwrap().contains("version 3.3.0.0"));
        assert!(note([0; 4]).unwrap().contains("doesn't say"));
    }

    #[test]
    fn reads_uninstall_commands_with_and_without_quotes() {
        for (command, parts) in [
            ("\"C:\\A b\\u.exe\" /x", Some(("C:\\A b\\u.exe", "/x"))),
            ("C:\\A b\\u.EXE /x", Some(("C:\\A b\\u.EXE", "/x"))),
            ("C:\\A b\\u.exe", Some(("C:\\A b\\u.exe", ""))),
            ("", None),
        ] {
            assert_eq!(split(command), parts);
        }
        let folders = [("ProgramW6432", "C:\\Program Files".to_owned())];
        assert_eq!(
            anywhere("c:\\program files\\A\\u.exe", &folders),
            "%ProgramW6432%\\A\\u.exe"
        );
        let x86 = "C:\\Program Files (x86)\\A\\u.exe";
        assert_eq!(anywhere(x86, &folders), x86);
    }

    #[test]
    fn puts_likely_apps_first() {
        assert!(likeness("WinMerge-2.16-x64-Setup", "WinMerge 2.16 x64") > 0);
        assert_eq!(likeness("WinMerge-2.16-x64-Setup", "Git"), 0);
    }

    #[test]
    fn says_when_it_is_not_a_program() {
        let folder = tempfile::tempdir().unwrap();
        let file = folder.path().join("a.exe");
        fs::write(&file, "<html>").unwrap();
        assert!(open(&file).unwrap_err().contains("doesn't look like"));
    }
}
