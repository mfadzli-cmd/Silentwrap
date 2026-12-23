//! The list of supported apps.
//!
//! Catalog text ends up in batch files, a PowerShell script and a web page, so
//! [`Catalog::from_json`] refuses characters that could change what those do.

use std::fmt;

use serde::Deserialize;

const BUILT_IN: &str = include_str!("../../../catalog/catalog.json");
const SCHEMA: u32 = 1;

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Catalog {
    schema: u32,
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
    /// The switches that make the installer silent.
    pub install_args: String,
    pub uninstall: Uninstall,
    pub registry: Registry,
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
}

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Uninstall {
    /// May start with `%ProgramW6432%`. `%ProgramFiles%` is refused, because
    /// Intune runs commands in a 32-bit process, where it means Program Files (x86).
    pub program: String,
    pub args: String,
}

/// Where the installed app and its version are found, under the 64-bit view of
/// `HKEY_LOCAL_MACHINE`.
///
/// The registry is used and not the program's file version, because a vendor's
/// file version can sort wrongly: Notepad++ 8.9.9.1 calls itself "8.991" and
/// 8.9.9 calls itself "8.99", which compares as newer than 8.9.9.1.
#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Registry {
    pub key: String,
    pub version_value: String,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct AppOption {
    pub id: String,
    pub label: String,
    pub install_args: String,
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

    fn check(&self) -> Result<(), String> {
        plain("id", &self.id)?;
        plain("name", &self.name)?;
        plain("publisher", &self.publisher)?;
        plain("tested", &self.tested)?;
        plain("installer.file_name", &self.installer.file_name)?;
        plain("install_args", &self.install_args)?;
        plain("uninstall.args", &self.uninstall.args)?;
        plain("registry.key", &self.registry.key)?;
        plain("registry.version_value", &self.registry.version_value)?;
        for option in &self.options {
            plain("options.id", &option.id)?;
            plain("options.label", &option.label)?;
            plain("options.install_args", &option.install_args)?;
        }

        let program = &self.uninstall.program;
        plain(
            "uninstall.program",
            program.strip_prefix("%ProgramW6432%").unwrap_or(program),
        )?;

        let parts: Vec<_> = self.version.split('.').collect();
        if !(2..=4).contains(&parts.len()) || parts.iter().any(|p| p.parse::<u32>().is_err()) {
            return Err(format!(
                "version '{}' must be 2 to 4 numbers with dots between them",
                self.version
            ));
        }
        if self.installer.file_name.contains(['/', '\\', ':']) {
            return Err("installer.file_name must be a name without a folder".into());
        }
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
        let sha = &self.installer.sha256;
        if sha.len() != 64 || !sha.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')) {
            return Err("installer.sha256 must be 64 lower-case hex digits".into());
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
        let catalog = Catalog::built_in();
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
