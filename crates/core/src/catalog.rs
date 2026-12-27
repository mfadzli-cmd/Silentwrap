//! The list of supported apps.
//!
//! Catalog text ends up in batch files, a PowerShell script and a web page, so
//! [`Catalog::from_json`] refuses characters that could change what those do.

use std::fmt;

use serde::Deserialize;
use unicode_normalization::UnicodeNormalization;

const BUILT_IN: &str = include_str!("../../../catalog/catalog.json");
pub(crate) const SCHEMA: u32 = 1;

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Catalog {
    schema: u32,
    /// When this list was published, such as "2026-12-24T09:30:00Z". Empty in
    /// the one that ships inside the program.
    #[serde(default)]
    pub published: String,
    pub apps: Vec<App>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct App {
    pub id: String,
    pub name: String,
    pub publisher: String,
    pub version: String,
    /// The day this version last passed the install and uninstall test, as YYYY-MM-DD.
    pub tested: String,
    pub installer: Installer,
    /// For an .exe, the switches that make it silent. For an .msi, extra
    /// properties, because Silentwrap already adds the silent switches.
    #[serde(default)]
    pub install_args: String,
    pub uninstall: Uninstall,
    pub detect: Detect,
    /// The version to detect, when the app calls itself something else than
    /// `version`: 7-Zip 26.06 is 26.6 in its program file.
    pub detect_version: Option<String>,
    #[serde(default)]
    pub options: Vec<AppOption>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Installer {
    pub url: String,
    pub file_name: String,
    /// Lower-case hex.
    pub sha256: String,
    /// Every host the download goes through, redirects included.
    pub hosts: Vec<String>,
    /// The download ends at one of many mirrors, which `hosts` can't list.
    /// For a site that runs Mirrorbits, as VideoLAN's does, `?https=1` in `url`
    /// leaves out the mirrors without https, which a download refuses.
    #[serde(default)]
    pub mirrors: bool,
    /// The address always gives the vendor's newest version, so the file stops
    /// matching `sha256` on the day of a release.
    #[serde(default)]
    pub newest_only: bool,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(untagged, deny_unknown_fields)]
pub enum Uninstall {
    /// The product code of an .msi, with its braces.
    Msi { msi_product: String },
    Program {
        /// May start with `%ProgramW6432%`, `%ProgramFiles(x86)%` or `%ProgramData%`. `%ProgramFiles%` is refused, because
        /// Intune runs commands in a 32-bit process, where it means Program Files (x86).
        program: String,
        args: String,
    },
}

/// Where the installed app and its version are found, on 64-bit Windows.
///
/// The app has to be found in the same place whatever its version, because the
/// packages update older ones.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "snake_case", deny_unknown_fields)]
pub enum Detect {
    /// A key under the 64-bit view of `HKEY_LOCAL_MACHINE`, and its value with
    /// the version. Most .msi files can't use this, because their key has the
    /// product code, which is new in every version.
    Registry { key: String, version_value: String },
    /// The file version of a program in the 64-bit Program Files. Check that
    /// it sorts: Notepad++ 8.9.9.1 calls itself "8.991" and 8.9.9 calls itself
    /// "8.99", which compares as newer.
    File { folder: String, name: String },
    /// For an .msi whose program has text in its file version, such as
    /// "Release 0.85". The program shows that some version is there, and the
    /// product code shows that it is this one. A PC with a newer version than
    /// the catalog counts as not having this one.
    Msi { folder: String, name: String },
    /// For an admin's own installer whose key is new in every version: the registry key of this version, and the one
    /// that any version of the app has, as an .msi does. Not for the catalog, because a newer
    /// version than the package counts as not having it, as with `Msi`.
    #[serde(skip)]
    Product {
        key: String,
        family_key: Option<String>,
        /// Also look at the version under `key`. Some .exe installers update
        /// an app without a new key, as Acrobat Reader's does.
        by_version: bool,
    },
}

/// Something to look for on a PC. See [`Detect`] for the places.
#[derive(Debug)]
pub enum Check<'a> {
    KeyExists(String),
    /// A key, and its value with the version.
    KeyVersion(String, &'a str),
    /// A folder and a file name.
    FileExists(&'a str, &'a str),
    FileVersion(&'a str, &'a str),
}

/// Something the admin can choose. It does one or more of these things.
#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct AppOption {
    pub id: String,
    pub label: String,
    /// Added to the install command.
    #[serde(default)]
    pub install_args: String,
    /// Shortcuts to delete from the shared desktop after installing.
    #[serde(default)]
    pub remove_shortcuts: Vec<String>,
    /// A file from the admin that goes to every PC, such as a licence.
    pub file: Option<OptionFile>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct OptionFile {
    /// What to ask for, such as "licence file".
    pub label: String,
    /// The folder on each PC, under `%ProgramData%`.
    pub folder: String,
    /// The name it gets there. The admin's file must have the same extension.
    pub name: String,
}

#[derive(Debug)]
pub struct CatalogError(String);

impl fmt::Display for CatalogError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "The app catalog can't be used: {}", self.0)
    }
}

impl std::error::Error for CatalogError {}

impl Catalog {
    /// The catalog that ships inside the program.
    pub fn built_in() -> Self {
        Self::from_json(BUILT_IN).expect("the built-in catalog is checked by a test")
    }

    /// A copy that stays the same, for tests that look at versions.
    #[cfg(test)]
    pub fn sample() -> Self {
        Self::from_json(include_str!("../testdata/catalog.json")).expect("a valid catalog")
    }

    pub fn from_json(json: &str) -> Result<Self, CatalogError> {
        let catalog: Self = serde_json::from_str(json).map_err(|e| CatalogError(e.to_string()))?;
        if catalog.schema != SCHEMA {
            return Err(CatalogError(format!(
                "it has format {}, but this version of Silentwrap reads format {SCHEMA}. Get the newest Silentwrap.",
                catalog.schema
            )));
        }
        for (i, app) in catalog.apps.iter().enumerate() {
            app.check()
                .map_err(|e| CatalogError(format!("{}: {e}", app.id)))?;
            if catalog.apps[..i].iter().any(|other| other.id == app.id) {
                return Err(CatalogError(format!("{} is listed twice", app.id)));
            }
        }
        Ok(catalog)
    }

    /// The day of this list, as YYYY-MM-DD: when it was published, or else the
    /// last day one of its versions was tested.
    pub fn day(&self) -> &str {
        match self.published.get(..10) {
            Some(day) => day,
            None => {
                let tested = self.apps.iter().map(|app| app.tested.as_str());
                tested.max().unwrap_or_default()
            }
        }
    }

    pub fn find(&self, id: &str) -> Option<&App> {
        self.apps.iter().find(|app| app.id.eq_ignore_ascii_case(id))
    }
}

impl App {
    /// "Notepad++_8.9.9.1", for file and folder names.
    pub fn package_name(&self) -> String {
        format!("{}_{}", self.name, self.version)
            .chars()
            .map(|c| if r#"<>:"/\|?* "#.contains(c) { '_' } else { c })
            .collect()
    }

    /// Notepad++, for tests.
    #[cfg(test)]
    pub fn sample() -> Self {
        let app = Catalog::sample().find("notepad-plus-plus").cloned();
        app.expect("the catalog has Notepad++")
    }

    pub fn is_msi(&self) -> bool {
        self.installer
            .file_name
            .to_ascii_lowercase()
            .ends_with(".msi")
    }

    /// What shows that some version of the app is installed.
    pub fn is_present(&self) -> Check<'_> {
        match &self.detect {
            Detect::Registry { key, .. } => Check::KeyExists(key.clone()),
            Detect::File { folder, name } | Detect::Msi { folder, name } => {
                Check::FileExists(folder, name)
            }
            Detect::Product {
                key, family_key, ..
            } => Check::KeyExists(family_key.as_ref().unwrap_or(key).clone()),
        }
    }

    /// What is gone once the uninstaller has finished.
    pub fn is_installed(&self) -> Check<'_> {
        match &self.detect {
            Detect::Product { key, .. } => Check::KeyExists(key.clone()),
            _ => self.is_present(),
        }
    }

    /// Whether this is the admin's own installer, which Silentwrap hasn't tested.
    pub fn is_own(&self) -> bool {
        self.tested.is_empty()
    }

    /// Whether the PCs that already have some version of the app can be found.
    pub fn finds_older(&self) -> bool {
        !matches!(
            self.detect,
            Detect::Product {
                family_key: None,
                ..
            }
        )
    }

    /// What shows that this version, or usually a newer one, is installed.
    pub fn is_patched(&self) -> Check<'_> {
        match (&self.detect, &self.uninstall) {
            (Detect::Registry { key, version_value }, _) => {
                Check::KeyVersion(key.clone(), version_value)
            }
            (
                Detect::Product {
                    key,
                    by_version: true,
                    ..
                },
                _,
            ) => Check::KeyVersion(key.clone(), "DisplayVersion"),
            (Detect::Product { key, .. }, _) => Check::KeyExists(key.clone()),
            (Detect::Msi { .. }, Uninstall::Msi { msi_product }) => Check::KeyExists(format!(
                "SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\{msi_product}"
            )),
            (Detect::File { folder, name } | Detect::Msi { folder, name }, _) => {
                Check::FileVersion(folder, name)
            }
        }
    }

    /// The version that detection compares with.
    pub fn detect_version(&self) -> &str {
        self.detect_version.as_deref().unwrap_or(&self.version)
    }

    fn check(&self) -> Result<(), String> {
        self.check_package()?;
        self.check_download()
    }

    /// Checks everything that ends up in a package.
    pub(crate) fn check_package(&self) -> Result<(), String> {
        plain("id", &self.id)?;
        plain("name", &self.name)?;
        plain("publisher", &self.publisher)?;
        file_name("installer.file_name", &self.installer.file_name)?;
        optional("install_args", &self.install_args)?;
        if self.install_args.is_empty() && !self.is_msi() {
            return Err("install_args is empty, so the installer wouldn't be silent".into());
        }

        match &self.uninstall {
            Uninstall::Msi { msi_product } => {
                let guid = msi_product
                    .strip_prefix('{')
                    .and_then(|p| p.strip_suffix('}'))
                    .unwrap_or_default();
                if guid.len() != 36 || !guid.chars().all(|c| c.is_ascii_hexdigit() || c == '-') {
                    return Err("the product code must be a GUID in braces".into());
                }
            }
            Uninstall::Program { program, args } => {
                let known = ["%ProgramW6432%", "%ProgramFiles(x86)%", "%ProgramData%"];
                let rest = known.iter().find_map(|folder| program.strip_prefix(folder));
                let rest = rest.unwrap_or(program);
                plain("uninstall.program", rest)?;
                plain("uninstall.args", args)?;
            }
        }
        match &self.detect {
            Detect::Registry { key, version_value } => {
                plain("detect.registry.key", key)?;
                plain("detect.registry.version_value", version_value)?;
            }
            Detect::File { folder, name } | Detect::Msi { folder, name } => {
                plain("detect.file.folder", folder)?;
                file_name("detect.file.name", name)?;
            }
            Detect::Product {
                key, family_key, ..
            } => {
                plain("detect.key", key)?;
                optional(
                    "detect.family_key",
                    family_key.as_deref().unwrap_or_default(),
                )?;
            }
        }
        if matches!(self.detect, Detect::Msi { .. })
            && !matches!(self.uninstall, Uninstall::Msi { .. })
        {
            return Err("detect.msi needs uninstall.msi_product".into());
        }
        for option in &self.options {
            plain("options.id", &option.id)?;
            plain("options.label", &option.label)?;
            optional("options.install_args", &option.install_args)?;
            for name in &option.remove_shortcuts {
                file_name("options.remove_shortcuts", name)?;
                if !name.ends_with(".lnk") {
                    return Err("options.remove_shortcuts must end with .lnk".into());
                }
            }
            if let Some(file) = &option.file {
                plain("options.file.label", &file.label)?;
                plain("options.file.folder", &file.folder)?;
                file_name("options.file.name", &file.name)?;
                if file.folder.contains("..") {
                    return Err("options.file.folder must stay under ProgramData".into());
                }
            }
        }

        for version in [self.version.as_str(), self.detect_version()] {
            let parts: Vec<_> = version.split('.').collect();
            if !(2..=4).contains(&parts.len()) || parts.iter().any(|p| p.parse::<u32>().is_err()) {
                return Err(format!(
                    "version '{version}' must be 2 to 4 numbers with dots between them"
                ));
            }
        }
        let sha = &self.installer.sha256;
        if sha.len() != 64 || !sha.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')) {
            return Err("installer.sha256 must be 64 lower-case hex digits".into());
        }
        Ok(())
    }

    fn check_download(&self) -> Result<(), String> {
        plain("tested", &self.tested)?;
        if !self.installer.url.starts_with("https://")
            || self
                .installer
                .url
                .contains(|c: char| c.is_whitespace() || "\"'<>".contains(c))
        {
            return Err("installer.url must be a plain https address".into());
        }
        if self.installer.hosts.is_empty() {
            return Err("installer.hosts is empty".into());
        }
        Ok(())
    }
}

/// Refuses characters with a meaning in batch files.
fn plain(field: &str, text: &str) -> Result<(), String> {
    match text
        .chars()
        .find(|&c| !matches!(c, ' '..='~') || "\"%&|<>^!`$".contains(c))
    {
        Some(c) => Err(format!("{field} contains {c:?}, which isn't allowed")),
        None if text.trim().is_empty() => Err(format!("{field} is empty")),
        None => Ok(()),
    }
}

/// Someone else's text without the characters that [`plain`] refuses, or
/// nothing if that leaves no letters or digits.
pub(crate) fn tidy(text: &str) -> Option<String> {
    let mut tidy = String::new();
    for c in text.chars() {
        match c {
            '&' => tidy.push_str("and"),
            '\'' | ' '..='~' if plain("", &format!("x{c}")).is_ok() => tidy.push(c),
            c if c.is_whitespace() => tidy.push(' '),
            // "ö" is "o" and a mark of its own.
            c => tidy.extend(std::iter::once(c).nfd().filter(char::is_ascii_alphanumeric)),
        }
    }
    let words: Vec<_> = tidy.split_whitespace().collect();
    let tidy = words.join(" ");
    tidy.contains(|c: char| c.is_ascii_alphanumeric())
        .then_some(tidy)
}

/// The settings that an admin adds to the installer's command. Quotes are fine
/// here, as in KEY="two words", because they are only in the command.
pub(crate) fn check_extra_args(args: &str) -> Result<(), String> {
    if !args.matches('"').count().is_multiple_of(2) {
        return Err("The extra settings have a quote that isn't closed.".into());
    }
    match optional("", &args.replace('"', "'")) {
        Ok(()) => Ok(()),
        Err(_) => Err(
            "The extra settings can't have line breaks, special letters or any of % & | < > ^ ! ` $."
                .into(),
        ),
    }
}

fn optional(field: &str, text: &str) -> Result<(), String> {
    if text.is_empty() {
        Ok(())
    } else {
        plain(field, text)
    }
}

fn file_name(field: &str, text: &str) -> Result<(), String> {
    plain(field, text)?;
    if text.contains(['/', '\\', ':']) {
        return Err(format!("{field} must be a name without a folder"));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn with(from: &str, to: &str) -> Result<Catalog, CatalogError> {
        assert!(BUILT_IN.contains(from), "{from}");
        Catalog::from_json(&BUILT_IN.replacen(from, to, 1))
    }

    #[test]
    fn built_in_catalog_is_valid() {
        assert!(!Catalog::built_in().apps.is_empty());
    }

    #[test]
    fn finds_an_app_by_id() {
        let catalog = Catalog::sample();
        let app = catalog.find("Notepad-Plus-Plus").unwrap();
        assert_eq!(app.package_name(), "Notepad++_8.9.9.1");
        assert!(catalog.find("nope").is_none());
    }

    #[test]
    fn refuses_text_that_could_run_as_a_command() {
        for bad in [
            "/S & calc",
            "/S %TEMP%",
            "/S > x",
            "/S\\n calc",
            "/S \\\" x",
        ] {
            let result = with(
                "\"install_args\": \"/S\"",
                &format!("\"install_args\": \"{bad}\""),
            );
            assert!(result.is_err(), "{bad}");
        }
    }

    #[test]
    fn refuses_the_32_bit_program_files() {
        assert!(with("%ProgramW6432%", "%ProgramFiles%").is_err());
    }

    #[test]
    fn refuses_http_and_paths_and_unknown_formats() {
        assert!(with("https://", "http://").is_err());
        assert!(with("\"file_name\": \"", "\"file_name\": \"..\\\\").is_err());
        let error = with("\"schema\": 1", "\"schema\": 2").unwrap_err();
        assert!(error.to_string().contains("newest Silentwrap"));
    }
}
