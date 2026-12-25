//! Gets the newest app list, so that a new app version doesn't need a new Silentwrap.
//!
//! The list says what runs as SYSTEM on every PC, so it counts only with a valid
//! signature. The file is one line with the signature, then the catalog that it signs.

use std::fmt;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};

use base64::Engine;
use base64::prelude::BASE64_STANDARD;
use ed25519_dalek::{Signature, VerifyingKey};

use crate::catalog::Catalog;
use crate::download::{DownloadError, Problem};
use crate::http::{Client, Failure, Response, Sink};

pub(crate) const HOST: &str = "raw.githubusercontent.com";
/// The number is the catalog's format, so an older Silentwrap keeps the list it can read.
pub(crate) const PATH: &str = "/mfadzli-cmd/Silentwrap/catalog/v1.txt";
const _: () = assert!(
    crate::catalog::SCHEMA == 1,
    "PATH needs the new format's number"
);

const PUBLIC_KEY: &str = include_str!("../../../catalog/public-key.txt");
const FILE: &str = "catalog.txt";
const MAX_SIZE: usize = 10 * 1024 * 1024;

#[derive(Debug)]
pub enum UpdateError {
    Download(DownloadError),
    /// The signature is wrong or missing.
    NotOurs,
    /// Older than the list this PC already has, which someone could be replaying.
    Older,
    Unreadable(String),
    Save(io::Error),
}

impl fmt::Display for UpdateError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Download(e) => e.fmt(f),
            Self::NotOurs => write!(
                f,
                "What came from {HOST} isn't signed by Silentwrap, so it wasn't used. Your network may have changed it."
            ),
            Self::Older => write!(
                f,
                "{HOST} sent an older list than this PC has, so it wasn't used."
            ),
            Self::Unreadable(e) => write!(f, "The new list couldn't be read: {e}"),
            Self::Save(e) => write!(f, "The new list couldn't be saved: {e}"),
        }
    }
}

impl std::error::Error for UpdateError {}

/// Where the newest list is kept.
pub fn folder() -> PathBuf {
    crate::download::data_folder()
}

/// The newest list on this PC: the last one downloaded, or the one inside the program.
pub fn saved(folder: &Path) -> Catalog {
    newer_of(read(folder, &public_key()), Catalog::built_in())
}

/// Downloads the newest list and keeps it for [`saved`].
pub fn update(folder: &Path) -> Result<(), UpdateError> {
    let client = Client::default();
    update_with(folder, &public_key(), &mut |sink| {
        client.get(HOST, PATH, Some(sink))
    })
}

fn public_key() -> VerifyingKey {
    parse_key(PUBLIC_KEY).expect("the public key is checked by a test")
}

fn parse_key(text: &str) -> Option<VerifyingKey> {
    let bytes = BASE64_STANDARD.decode(text.trim()).ok()?;
    VerifyingKey::from_bytes(&bytes.try_into().ok()?).ok()
}

/// A new Silentwrap can come with a newer list than the last one downloaded.
fn newer_of(downloaded: Option<Catalog>, built_in: Catalog) -> Catalog {
    match downloaded {
        Some(downloaded) if downloaded.day() >= built_in.day() => downloaded,
        _ => built_in,
    }
}

fn read(folder: &Path, key: &VerifyingKey) -> Option<Catalog> {
    open(&fs::read(folder.join(FILE)).ok()?, key).ok()
}

/// Checks the signature before anything else looks at the text.
fn open(file: &[u8], key: &VerifyingKey) -> Result<Catalog, UpdateError> {
    let end = file.iter().position(|&b| b == b'\n');
    let (signature, rest) = file.split_at(end.ok_or(UpdateError::NotOurs)?);
    let json = &rest[1..];
    BASE64_STANDARD
        .decode(signature)
        .ok()
        .and_then(|bytes| Signature::from_slice(&bytes).ok())
        .filter(|signature| key.verify_strict(json, signature).is_ok())
        .ok_or(UpdateError::NotOurs)?;

    let unreadable = |e: String| UpdateError::Unreadable(e);
    let json = str::from_utf8(json).map_err(|e| unreadable(e.to_string()))?;
    Catalog::from_json(json).map_err(|e| unreadable(e.to_string()))
}

type Get<'a> = dyn FnMut(&mut Sink) -> Result<Response, Failure> + 'a;

fn update_with(folder: &Path, key: &VerifyingKey, get: &mut Get) -> Result<(), UpdateError> {
    let failed = |problem| {
        UpdateError::Download(DownloadError {
            problem,
            host: HOST.to_owned(),
            code: None,
        })
    };
    let mut file = Vec::new();
    let answer = get(&mut |bytes, _| {
        if file.len() + bytes.len() > MAX_SIZE {
            return Err(io::ErrorKind::FileTooLarge.into());
        }
        file.extend_from_slice(bytes);
        Ok(())
    })
    .map_err(|failure| UpdateError::Download(DownloadError::from_failure(failure, HOST)))?;
    match answer.status {
        200 => {}
        407 => return Err(failed(Problem::ProxySignIn)),
        status @ (403 | 451) => return Err(failed(Problem::Refused(status))),
        status => return Err(failed(Problem::Status(status))),
    }

    let new = open(&file, key)?;
    if read(folder, key).is_some_and(|old| old.published > new.published) {
        return Err(UpdateError::Older);
    }
    let save = || {
        fs::create_dir_all(folder)?;
        let mut target = tempfile::NamedTempFile::new_in(folder)?;
        io::Write::write_all(&mut target, &file)?;
        target.persist(folder.join(FILE))?;
        Ok(())
    };
    save().map_err(UpdateError::Save)
}

#[cfg(test)]
mod tests {
    use super::*;
    use ed25519_dalek::{Signer, SigningKey};

    fn key(seed: u8) -> SigningKey {
        SigningKey::from_bytes(&[seed; 32])
    }

    /// The built-in list with another date and one other version, signed.
    fn list(published: &str, version: &str, key: &SigningKey) -> Vec<u8> {
        let json = include_str!("../testdata/catalog.json")
            .replacen('{', &format!("{{\"published\": \"{published}\","), 1)
            .replacen("\"26.06\"", &format!("\"{version}\""), 1);
        let signature = BASE64_STANDARD.encode(key.sign(json.as_bytes()).to_bytes());
        format!("{signature}\n{json}").into_bytes()
    }

    fn get(folder: &Path, status: u16, file: &[u8]) -> Result<(), UpdateError> {
        update_with(folder, &key(1).verifying_key(), &mut |sink| {
            if status == 200 {
                sink(file, None).map_err(Failure::Write)?;
            }
            Ok(Response {
                status,
                location: None,
            })
        })
    }

    fn version(folder: &Path) -> Option<String> {
        let list = read(folder, &key(1).verifying_key())?;
        Some(list.find("7-zip").unwrap().version.clone())
    }

    #[test]
    fn our_public_key_is_valid() {
        public_key();
    }

    #[test]
    fn a_new_list_replaces_the_old_one() {
        let folder = tempfile::tempdir().unwrap();
        let folder = folder.path();
        get(folder, 200, &list("2027-01-01T00:00:00Z", "27.01", &key(1))).unwrap();
        get(folder, 200, &list("2027-01-02T00:00:00Z", "27.02", &key(1))).unwrap();
        assert_eq!(version(folder).unwrap(), "27.02");

        let replayed = get(folder, 200, &list("2027-01-01T00:00:00Z", "27.01", &key(1)));
        assert!(matches!(replayed, Err(UpdateError::Older)));
        assert_eq!(version(folder).unwrap(), "27.02");
    }

    #[test]
    fn only_our_signature_counts() {
        let folder = tempfile::tempdir().unwrap();
        let folder = folder.path();
        let mut changed = list("2027-01-01T00:00:00Z", "27.01", &key(1));
        let last = changed.len() - 1;
        changed[last] = b' ';
        for file in [
            changed,
            list("2027-01-01T00:00:00Z", "27.01", &key(2)),
            b"<html>This is blocked</html>".to_vec(),
            Vec::new(),
        ] {
            assert!(matches!(get(folder, 200, &file), Err(UpdateError::NotOurs)));
        }
        assert!(version(folder).is_none());

        // Also when the saved file is changed later.
        fs::write(
            folder.join(FILE),
            list("2027-01-01T00:00:00Z", "9", &key(2)),
        )
        .unwrap();
        assert!(version(folder).is_none());
    }

    #[test]
    fn says_when_the_network_refuses() {
        let folder = tempfile::tempdir().unwrap();
        let error = get(folder.path(), 407, b"").unwrap_err();
        assert!(error.to_string().contains("proxy asked for a user name"));
    }

    #[test]
    fn a_newer_program_beats_an_older_download() {
        let catalog = |day: &str| {
            let mut catalog = Catalog::built_in();
            catalog.published = day.to_owned();
            catalog
        };
        let pick = |downloaded: &str| {
            let picked = newer_of(Some(catalog(downloaded)), catalog("2027-02-01T00:00:00Z"));
            picked.published
        };
        assert_eq!(pick("2027-01-01T00:00:00Z"), "2027-02-01T00:00:00Z");
        assert_eq!(pick("2027-03-01T00:00:00Z"), "2027-03-01T00:00:00Z");
        assert!(newer_of(None, Catalog::built_in()).published.is_empty());
    }
}
