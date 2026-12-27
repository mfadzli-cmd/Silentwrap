//! Reads an installer that the admin brings, and works out the rest of what
//! the catalog says about the apps in it. Only for .msi files: they say how to
//! install, find and uninstall themselves. For .exe files, see [`crate::exe`].

use std::path::{Path, PathBuf};
use std::{fs, io};

use msi::{Package, Select, Value};

use crate::catalog::{App, Detect, Installer, Uninstall, tidy};
use crate::download;

const COMPRESSED_FILES_ELSEWHERE: &str = "It needs other files that come next to it, and Silentwrap can only take one file. Ask the vendor for an .msi with everything inside, sometimes called the enterprise or offline installer.";

/// An app that isn't in the catalog, so nobody at Silentwrap has tested it.
#[derive(Debug, Clone)]
pub struct Own {
    pub app: App,
    pub file: PathBuf,
    /// Something the admin should know before using it.
    pub note: Option<String>,
}

/// Works out how to install, find and uninstall the app in `file`.
/// The error is a sentence for the admin.
pub fn read(file: &Path) -> Result<Own, String> {
    let extension = file.extension().unwrap_or_default().to_ascii_lowercase();
    if extension != "msi" {
        return Err("Silentwrap can only use your own .msi and .exe files.".into());
    }
    let unreadable = |e: io::Error| format!("{} couldn't be read: {e}", file.display());
    let mut package = Package::open(fs::File::open(file).map_err(unreadable)?)
        .map_err(|e| format!("This doesn't look like a working .msi file: {e}"))?;

    let properties = rows(&mut package, "Property", ["Property", "Value"])?;
    let property = |name: &str| {
        let row = properties
            .iter()
            .find(|[key, _]| key.as_str() == Some(name));
        row.and_then(|[_, value]| value.as_str())
            .unwrap_or_default()
    };
    let arch = package.summary_info().arch().unwrap_or_default();
    if arch.to_ascii_lowercase().starts_with("arm") {
        return Err("This .msi is for Arm PCs, and Silentwrap only makes packages for x64.".into());
    }
    let is_32_bit = !arch.eq_ignore_ascii_case("x64");
    if needs_other_files(&mut package)? {
        return Err(COMPRESSED_FILES_ELSEWHERE.into());
    }

    let product_code = property("ProductCode").to_ascii_uppercase();
    let upgrade_code = property("UpgradeCode").to_ascii_uppercase();
    let file_name = file.file_name().unwrap_or_default().to_string_lossy();
    let file_name = tidy(&file_name).unwrap_or_else(|| "installer.msi".into());
    let sha256 = download::sha256(file).map_err(unreadable)?;
    let app = App {
        id: format!("own-{}", &sha256[..16]),
        name: tidy(property("ProductName"))
            .map(|name| short_name(&name, property("ProductVersion")))
            .unwrap_or_else(|| file_name[..file_name.len() - 4].to_owned()),
        publisher: tidy(property("Manufacturer")).unwrap_or_else(|| "Unknown".into()),
        version: property("ProductVersion").to_owned(),
        tested: String::new(),
        installer: Installer {
            url: String::new(),
            file_name,
            sha256,
            hosts: Vec::new(),
            mirrors: false,
            newest_only: false,
        },
        // Without this, some files install only for the account that runs them,
        // which is SYSTEM.
        install_args: match property("ALLUSERS") {
            "1" => String::new(),
            _ => "ALLUSERS=1".into(),
        },
        detect: Detect::Product {
            key: format!(
                "SOFTWARE\\{}Microsoft\\Windows\\CurrentVersion\\Uninstall\\{product_code}",
                if is_32_bit { "WOW6432Node\\" } else { "" }
            ),
            family_key: packed(&upgrade_code).map(|code| {
                format!(
                    "SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Installer\\UpgradeCodes\\{code}"
                )
            }),
            by_version: false,
        },
        uninstall: Uninstall::Msi {
            msi_product: product_code,
        },
        detect_version: None,
        options: Vec::new(),
    };
    app.check_package()
        .map_err(|e| format!("Silentwrap can't use this .msi: {e}"))?;

    let note = (!replaces_older(&mut package, &upgrade_code)?).then_some(
        "This installer doesn't say that it replaces older versions. Try the update on a test PC that has the old version."
            .to_owned(),
    );
    Ok(Own {
        app,
        file: file.to_owned(),
        note,
    })
}

/// "PuTTY" for "PuTTY release 0.85 (64-bit)", because the version is shown next
/// to the name, and the name should stay the same when the version changes.
pub(crate) fn short_name(name: &str, version: &str) -> String {
    let mut words: Vec<_> = name.split(' ').collect();
    if let Some(open) = words.iter().rposition(|word| word.starts_with('('))
        && open > 0
        && words[open..].concat().contains("64")
        && name.ends_with(')')
    {
        words.truncate(open);
    }
    if words.len() > 1
        && words[words.len() - 1].contains('.')
        && version.starts_with(words[words.len() - 1])
    {
        words.pop();
        if words.len() > 1
            && ["release", "version"].contains(&words[words.len() - 1].to_lowercase().as_str())
        {
            words.pop();
        }
    }
    words.join(" ")
}

/// These columns of every row. A table or column that isn't there has no rows.
fn rows<const N: usize>(
    package: &mut Package<fs::File>,
    table: &str,
    columns: [&str; N],
) -> Result<Vec<[Value; N]>, String> {
    let has_all = |table: &msi::Table| columns.iter().all(|column| table.has_column(column));
    if !package.get_table(table).is_some_and(has_all) {
        return Ok(Vec::new());
    }
    let found = package
        .select_rows(Select::table(table))
        .map_err(|e| format!("This .msi file is damaged: {e}"))?;
    Ok(found
        .map(|row| columns.map(|column| row[column].clone()))
        .collect())
}

fn needs_other_files(package: &mut Package<fs::File>) -> Result<bool, String> {
    let has_files = !rows(package, "File", ["File"])?.is_empty();
    let media = rows(package, "Media", ["Cabinet"])?;
    let cabinets: Vec<_> = media.iter().filter_map(|[name]| name.as_str()).collect();
    // A # means that the cabinet is inside the .msi.
    let outside = cabinets.iter().any(|name| !name.starts_with('#'));
    Ok(outside || (has_files && cabinets.is_empty()))
}

/// Whether installing it takes older versions off first.
fn replaces_older(package: &mut Package<fs::File>, upgrade_code: &str) -> Result<bool, String> {
    const ONLY_DETECT: i32 = 2;
    let upgrades = rows(package, "Upgrade", ["UpgradeCode", "Attributes"])?;
    Ok(upgrades.iter().any(|[code, attributes]| {
        code.as_str()
            .is_some_and(|c| c.eq_ignore_ascii_case(upgrade_code))
            && attributes.as_int().unwrap_or_default() & ONLY_DETECT == 0
    }))
}

/// A GUID the way Windows Installer writes it in its own registry keys: the
/// first three groups backwards, then each pair of the rest backwards.
pub(crate) fn packed(guid: &str) -> Option<String> {
    let guid = guid.strip_prefix('{')?.strip_suffix('}')?;
    let groups: Vec<_> = guid.split('-').collect();
    if groups.iter().map(|g| g.len()).ne([8, 4, 4, 4, 12])
        || !groups
            .iter()
            .all(|g| g.bytes().all(|b| b.is_ascii_hexdigit()))
    {
        return None;
    }
    let mut packed = String::new();
    for group in &groups[..3] {
        packed.extend(group.chars().rev());
    }
    for pair in groups[3..].concat().as_bytes().chunks(2) {
        packed.extend(pair.iter().rev().map(|&b| char::from(b)));
    }
    Some(packed)
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::catalog::Check;
    use crate::commands;
    use crate::package::{self, Audience, Choices, Target};
    use msi::{Column, Insert, PackageType};

    const PRODUCT: &str = "{3BB9EA8C-8ED1-32BE-B987-81824D84FA03}";
    const UPGRADE: &str = "{C1DFDF69-5945-32F2-A35E-EE94C99C7CF4}";

    /// Writes a small .msi with these properties on top of the usual ones.
    pub fn sample(file: &Path, arch: &str, cabinet: &str, properties: &[(&str, &str)]) {
        let new = fs::File::options()
            .read(true)
            .write(true)
            .create(true)
            .truncate(true)
            .open(file)
            .unwrap();
        let mut package = Package::create(PackageType::Installer, new).unwrap();
        package.summary_info_mut().set_arch(arch);
        let usual = [
            ("ProductName", "Müller & Söhne Tool™"),
            ("Manufacturer", "Müller & Söhne"),
            ("ProductVersion", "4.2.1"),
            ("ProductCode", PRODUCT),
            ("UpgradeCode", UPGRADE),
        ];
        let kept = usual
            .iter()
            .filter(|(name, _)| !properties.iter().any(|(other, _)| other == name));
        let all = kept
            .chain(properties)
            .filter(|(_, value)| !value.is_empty())
            .map(|(name, value)| vec![Value::from(*name), Value::from(*value)])
            .collect();
        let mut table = |name: &str, columns, rows| {
            package.create_table(name, columns).unwrap();
            package.insert_rows(Insert::into(name).rows(rows)).unwrap();
        };
        table(
            "Property",
            vec![
                Column::build("Property").primary_key().id_string(72),
                Column::build("Value").text_string(0),
            ],
            all,
        );
        table(
            "Media",
            vec![
                Column::build("DiskId").primary_key().int16(),
                Column::build("Cabinet").nullable().string(255),
            ],
            vec![vec![Value::Int(1), Value::from(cabinet)]],
        );
        table(
            "Upgrade",
            vec![
                Column::build("UpgradeCode").primary_key().string(38),
                Column::build("Attributes").int32(),
            ],
            vec![vec![Value::from(UPGRADE), Value::Int(1)]],
        );
        package.flush().unwrap();
    }

    fn read_sample(arch: &str, cabinet: &str, properties: &[(&str, &str)]) -> Result<Own, String> {
        let folder = tempfile::tempdir().unwrap();
        let file = folder.path().join("Tool Setup.MSI");
        sample(&file, arch, cabinet, properties);
        read(&file)
    }

    #[test]
    fn an_msi_says_how_to_install_find_and_uninstall_it() {
        let own = read_sample("x64", "#cab1", &[]).unwrap();
        let app = &own.app;
        assert_eq!(app.name, "Muller and Sohne Tool");
        assert_eq!(app.publisher, "Muller and Sohne");
        assert_eq!(app.version, "4.2.1");
        assert_eq!(own.note, None);
        assert_eq!(
            commands::install_line(app, &[]),
            "msiexec /i \"Tool Setup.MSI\" /qn /norestart ALLUSERS=1"
        );
        let uninstall = commands::uninstall_cmd(app);
        assert!(uninstall.contains(&format!("msiexec /x {PRODUCT} /qn")));
        let key = format!("SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\{PRODUCT}");
        assert!(uninstall.contains(&format!("\"HKLM\\{key}\" /reg:64")));
        assert!(matches!(app.is_patched(), Check::KeyExists(k) if k == key));
        assert!(matches!(app.is_present(), Check::KeyExists(k)
            if k.ends_with("\\Installer\\UpgradeCodes\\96FDFD1C54952F233AE5EE499CC9C74F")));
    }

    #[test]
    fn the_name_leaves_out_the_version() {
        for (name, version, short) in [
            ("PuTTY release 0.85 (64-bit)", "0.85.0.0", "PuTTY"),
            ("7-Zip 26.06 (x64 edition)", "26.06.00.0", "7-Zip"),
            ("WinZip 29.0", "29.0.16416", "WinZip"),
            ("Zoom Workplace (64-bit)", "7.3.55624", "Zoom Workplace"),
            ("Tool 365 (Finance)", "365.1", "Tool 365 (Finance)"),
            ("(64-bit)", "1.0", "(64-bit)"),
        ] {
            assert_eq!(short_name(name, version), short);
        }
    }

    #[test]
    fn a_32_bit_msi_is_found_in_the_32_bit_registry() {
        let own = read_sample("Intel", "#cab1", &[("ALLUSERS", "1")]).unwrap();
        assert!(matches!(own.app.is_patched(), Check::KeyExists(k)
            if k.starts_with("SOFTWARE\\WOW6432Node\\Microsoft\\")));
        assert_eq!(own.app.install_args, "");
    }

    #[test]
    fn says_why_a_file_cannot_be_used() {
        let error =
            |arch, cabinet, properties: &[_]| read_sample(arch, cabinet, properties).unwrap_err();
        assert!(error("Arm64", "#cab1", &[]).contains("Arm"));
        assert!(error("x64", "Data1.cab", &[]).contains("other files"));
        assert!(error("x64", "#cab1", &[("ProductCode", "")]).contains("product code"));
        assert!(error("x64", "#cab1", &[("ProductVersion", "4\" & calc")]).contains("version"));

        let folder = tempfile::tempdir().unwrap();
        let file = folder.path().join("a.msi");
        fs::write(&file, "<html>").unwrap();
        assert!(read(&file).unwrap_err().contains("doesn't look like"));
        assert!(read(Path::new("a.zip")).unwrap_err().contains(".msi and"));
        assert!(
            read(Path::new("no.msi"))
                .unwrap_err()
                .contains("couldn't be read")
        );
    }

    #[test]
    fn without_a_family_it_cannot_look_for_older_versions() {
        let folder = tempfile::tempdir().unwrap();
        let file = folder.path().join("a.msi");
        sample(&file, "x64", "#cab1", &[("UpgradeCode", "")]);
        let own = read(&file).unwrap();
        assert!(own.note.is_some());
        let mut choices = Choices::default();
        assert!(package::preview(&own.app, &choices).is_err());
        choices.audience = Audience::Everyone;
        package::preview(&own.app, &choices).unwrap();
    }

    #[test]
    fn a_licence_key_is_in_the_command_but_not_in_the_report() {
        let folder = tempfile::tempdir().unwrap();
        let file = folder.path().join("a.msi");
        sample(&file, "x64", "#cab1", &[]);
        let own = read(&file).unwrap();
        let mut choices = Choices {
            extra_args: " LICENSEKEY=\"AB 12\" ".into(),
            ..Choices::default()
        };
        let made = package::make(&own.app, &choices, &file, Target::Folder, folder.path()).unwrap();
        let text = |name| fs::read_to_string(made.join(name)).unwrap();
        assert!(text("install.cmd").contains(" ALLUSERS=1 LICENSEKEY=\"AB 12\"\r\n"));
        let report = text("report.html");
        assert!(report.contains("hasn't tested") && !report.contains("AB 12"));

        let changed = folder.path().join("b.msi");
        fs::write(&changed, "MZ").unwrap();
        let error = package::make(&own.app, &choices, &changed, Target::Folder, folder.path());
        assert!(error.unwrap_err().to_string().contains("Add it again"));

        for bad in ["A=1 & calc", "A=\"1", "A=%PATH%", "A=1\r\ncalc"] {
            choices.extra_args = bad.into();
            assert!(package::preview(&own.app, &choices).is_err(), "{bad}");
        }
        choices.extra_args = "A=1".into();
        assert!(package::preview(&App::sample(), &choices).is_err());
    }
}
