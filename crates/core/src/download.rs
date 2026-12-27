//! Downloads a vendor's installer and checks that it is the file we tested.

use std::fmt;
use std::fs::{self, File};
use std::io::{self, Read, Write};
use std::ops::ControlFlow;
use std::path::{Path, PathBuf};

use sha2::{Digest, Sha256};

use crate::catalog::App;
use crate::http::{Client, Failure, Response, Sink};

const MAX_REDIRECTS: usize = 8;
/// How often to ask for another mirror, for an app that is downloaded from one.
const MIRROR_TRIES: usize = 4;

/// Why a file couldn't be downloaded or used.
#[derive(Debug)]
pub struct DownloadError {
    pub problem: Problem,
    /// The address that failed. After a redirect it isn't the app's own address.
    pub host: String,
    /// The Windows error number, when there is one.
    pub code: Option<u32>,
}

#[derive(Debug)]
pub enum Problem {
    /// The name lookup failed.
    NameNotFound,
    /// Nothing answered, or the connection was refused or cut.
    CannotConnect,
    /// The proxy wants a user name and password (407).
    ProxySignIn,
    /// The site or a proxy said no (403, or 451).
    Refused(u16),
    /// The certificate isn't trusted.
    Certificate,
    /// The site answered, but not with the file.
    Status(u16),
    /// The download ended before the whole file was there.
    Cut,
    /// Not the file in the catalog. Holds the SHA-256 it has.
    WrongFile(String),
    /// A newer installer than the catalog's, from a vendor that only offers its
    /// newest one. Holds the SHA-256 it has.
    NewerVersion(String),
    Disk(io::Error),
    /// The caller's progress function stopped it.
    Cancelled,
    Other(String),
}

impl DownloadError {
    /// Whether the network could be the cause, so that asking the security team
    /// for access, or for the file, makes sense.
    pub fn may_be_blocked(&self) -> bool {
        match self.problem {
            Problem::NameNotFound
            | Problem::CannotConnect
            | Problem::ProxySignIn
            | Problem::Refused(_)
            | Problem::Certificate => true,
            // Many networks answer with a "this is blocked" page.
            Problem::WrongFile(_) => !self.host.is_empty(),
            Problem::NewerVersion(_)
            | Problem::Cut
            | Problem::Status(_)
            | Problem::Disk(_)
            | Problem::Cancelled
            | Problem::Other(_) => false,
        }
    }

    pub(crate) fn from_failure(failure: Failure, host: &str) -> Self {
        let (problem, code) = match failure {
            Failure::NameNotFound(code) => (Problem::NameNotFound, Some(code)),
            Failure::CannotConnect(code) => (Problem::CannotConnect, Some(code)),
            Failure::Certificate(code) => (Problem::Certificate, Some(code)),
            Failure::Other(text) => (Problem::Other(text), None),
            Failure::Write(e) => (Problem::Disk(e), None),
        };
        Self {
            problem,
            host: host.to_owned(),
            code,
        }
    }
}

impl fmt::Display for DownloadError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let host = &self.host;
        match &self.problem {
            Problem::NameNotFound => write!(f, "{host} wasn't found. DNS may be blocking it."),
            Problem::CannotConnect => write!(
                f,
                "The connection to {host} (port 443) looks blocked. A firewall or proxy usually causes this."
            ),
            Problem::ProxySignIn => write!(
                f,
                "The proxy asked for a user name and password before it would open {host}."
            ),
            Problem::Refused(status) => {
                write!(f, "The download from {host} was refused (status {status}).")
            }
            Problem::Certificate => write!(
                f,
                "The certificate for {host} isn't trusted. Security inspection on your network may be changing the connection."
            ),
            Problem::Status(status) => {
                write!(f, "{host} didn't send the file (status {status}).")
            }
            Problem::Cut => write!(f, "The download from {host} stopped before the end."),
            Problem::WrongFile(sha256) if !host.is_empty() => write!(
                f,
                "What came from {host} isn't the file we tested, so it wasn't used. Your network may have replaced it, or the vendor changed it. Its SHA-256 is {sha256}."
            ),
            Problem::WrongFile(sha256) => write!(
                f,
                "This isn't the file we tested, so it wasn't used. Its SHA-256 is {sha256}."
            ),
            Problem::NewerVersion(sha256) => write!(
                f,
                "This looks like a newer version than the one we tested, so it wasn't used. The vendor only offers its newest version. A newer Silentwrap may support it. Its SHA-256 is {sha256}."
            ),
            Problem::Cancelled => f.write_str("The download was cancelled."),
            Problem::Disk(e) => write!(f, "The file couldn't be read or saved: {e}"),
            Problem::Other(e) => write!(f, "The download from {host} failed: {e}."),
        }?;
        match self.code {
            Some(code) if code != 0 => write!(f, " (Windows error {code})"),
            _ => Ok(()),
        }
    }
}

impl std::error::Error for DownloadError {}

/// Gets the bytes so far and, if known, the full size. `Break` stops the download.
pub type Progress<'a> = dyn FnMut(u64, Option<u64>) -> ControlFlow<()> + 'a;

/// Silentwrap's own folder on this PC.
pub(crate) fn data_folder() -> PathBuf {
    std::env::var_os("LOCALAPPDATA")
        .map_or_else(std::env::temp_dir, PathBuf::from)
        .join("Silentwrap")
}

/// Where installers are kept, so making a second package doesn't download again.
pub fn folder() -> PathBuf {
    data_folder().join("Downloads")
}

/// Downloads the app's installer into `folder` and returns its path.
///
/// A file from an earlier run is used again if it is still the right one.
pub fn download(
    app: &App,
    folder: &Path,
    progress: &mut Progress,
) -> Result<PathBuf, DownloadError> {
    let client = Client::default();
    fetch(app, folder, progress, &mut |host, path, sink| {
        client.get(host, path, Some(sink))
    })
}

/// The file's SHA-256, in lower-case hex.
pub(crate) fn sha256(file: &Path) -> io::Result<String> {
    Ok(hex(read_all(file)?.0))
}

/// Checks that `file` is exactly the installer in the catalog.
pub fn check_file(app: &App, file: &Path) -> Result<(), DownloadError> {
    let (sha, start) = read_all(file).map_err(|e| DownloadError {
        problem: Problem::Disk(e),
        host: String::new(),
        code: None,
    })?;
    check_hash(app, sha, &start, "")
}

/// The hash of the whole file, and its first bytes.
fn read_all(file: &Path) -> io::Result<(Sha256, Vec<u8>)> {
    let mut input = File::open(file)?;
    let mut sha = Sha256::new();
    let mut start = Vec::new();
    let mut buffer = vec![0u8; 64 * 1024];
    loop {
        let read = input.read(&mut buffer)?;
        if read == 0 {
            return Ok((sha, start));
        }
        sha.update(&buffer[..read]);
        keep_start(&mut start, &buffer[..read]);
    }
}

type Get<'a> = dyn FnMut(&str, &str, &mut Sink) -> Result<Response, Failure> + 'a;

fn fetch(
    app: &App,
    folder: &Path,
    progress: &mut Progress,
    get: &mut Get,
) -> Result<PathBuf, DownloadError> {
    let target = folder.join(&app.installer.file_name);
    if target.is_file() && check_file(app, &target).is_ok() {
        return Ok(target);
    }

    let (first_host, _) = split(&app.installer.url)?;
    let tries = if app.installer.mirrors {
        MIRROR_TRIES
    } else {
        1
    };
    let mut result = fetch_once(app, &target, progress, get);
    for _ in 1..tries {
        match &result {
            // Mirrors can be down, behind, or cut a download short.
            Err(e)
                if e.host != first_host
                    && !matches!(e.problem, Problem::Cancelled | Problem::Disk(_)) =>
            {
                result = fetch_once(app, &target, progress, get);
            }
            _ => break,
        }
    }
    result.map(|()| target)
}

fn fetch_once(
    app: &App,
    target: &Path,
    progress: &mut Progress,
    get: &mut Get,
) -> Result<(), DownloadError> {
    let folder = target.parent().unwrap_or(Path::new("."));
    let mut url = app.installer.url.clone();
    for _ in 0..=MAX_REDIRECTS {
        let (host, path) = split(&url)?;
        let error = |problem, code| DownloadError {
            problem,
            host: host.to_owned(),
            code,
        };
        let disk = |e| error(Problem::Disk(e), None);

        fs::create_dir_all(folder).map_err(disk)?;
        // Deleted by itself unless it turns out to be the right file.
        let mut partial = tempfile::NamedTempFile::new_in(folder).map_err(disk)?;
        let mut sha = Sha256::new();
        let mut start = Vec::new();
        let mut done = 0u64;
        let mut full_size = None;
        let mut cancelled = false;
        let answer = get(host, path, &mut |bytes, size| {
            sha.update(bytes);
            keep_start(&mut start, bytes);
            done += bytes.len() as u64;
            full_size = size;
            if progress(done, size).is_break() {
                cancelled = true;
                return Err(io::ErrorKind::Interrupted.into());
            }
            partial.write_all(bytes)
        });
        if cancelled {
            return Err(error(Problem::Cancelled, None));
        }
        let answer = answer.map_err(|failure| DownloadError::from_failure(failure, host))?;

        match (answer.status, answer.location) {
            (200, _) => {
                if full_size.is_some_and(|size| done < size) {
                    return Err(error(Problem::Cut, None));
                }
                check_hash(app, sha, &start, host)?;
                partial.persist(target).map_err(|e| disk(e.error))?;
                return Ok(());
            }
            (301 | 302 | 303 | 307 | 308, Some(to)) => {
                url = if to.starts_with('/') && !to.starts_with("//") {
                    format!("https://{host}{to}")
                } else {
                    to
                };
            }
            (407, _) => return Err(error(Problem::ProxySignIn, None)),
            (status @ (403 | 451), _) => return Err(error(Problem::Refused(status), None)),
            (status, _) => return Err(error(Problem::Status(status), None)),
        }
    }
    let (host, _) = split(&url)?;
    Err(DownloadError {
        problem: Problem::Other("it redirected too many times".into()),
        host: host.to_owned(),
        code: None,
    })
}

const MSI: &[u8] = b"\xD0\xCF\x11\xE0";
const EXE: &[u8] = b"MZ";

/// Keeps the first bytes, which say what kind of file it is.
fn keep_start(start: &mut Vec<u8>, bytes: &[u8]) {
    let missing = MSI.len() - start.len();
    start.extend(bytes.iter().take(missing));
}

fn hex(sha: Sha256) -> String {
    sha.finalize().iter().map(|b| format!("{b:02x}")).collect()
}

fn check_hash(app: &App, sha: Sha256, start: &[u8], host: &str) -> Result<(), DownloadError> {
    let actual = hex(sha);
    if actual == app.installer.sha256 {
        Ok(())
    } else {
        // A "this is blocked" page isn't an installer.
        let installer = start.starts_with(MSI) || start.starts_with(EXE);
        Err(DownloadError {
            problem: if app.installer.newest_only && installer {
                Problem::NewerVersion(actual)
            } else {
                Problem::WrongFile(actual)
            },
            host: host.to_owned(),
            code: None,
        })
    }
}

/// Splits an https address into its host and the rest. Only port 443 is used.
pub(crate) fn split(url: &str) -> Result<(&str, &str), DownloadError> {
    let parts = url.strip_prefix("https://").map(|rest| {
        let end = rest.find(['/', '?', '#']).unwrap_or(rest.len());
        rest.split_at(end)
    });
    match parts {
        Some((host, path))
            if !host.is_empty()
                && !host.contains([':', '@'])
                && (path.is_empty() || path.starts_with('/')) =>
        {
            Ok((host, if path.is_empty() { "/" } else { path }))
        }
        _ => Err(DownloadError {
            problem: Problem::Other(format!(
                "it was sent on to {url}, which isn't a safe address"
            )),
            host: "the site".into(),
            code: None,
        }),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const FILE: &[u8] = b"the installer";

    fn app() -> App {
        let mut app = App::sample();
        app.installer.url = "https://vendor.example/app.exe".into();
        app.installer.sha256 = Sha256::digest(FILE)
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect();
        app
    }

    /// Plays a pretend network: each address has a status, and a redirect or a body.
    fn run(pages: &[(&str, u16, &str)]) -> (Result<PathBuf, DownloadError>, tempfile::TempDir) {
        let folder = tempfile::tempdir().unwrap();
        let result = fetch(
            &app(),
            folder.path(),
            &mut |_, _| ControlFlow::Continue(()),
            &mut |host, path, sink| {
                let url = format!("{host}{path}");
                let Some((_, status, text)) = pages.iter().find(|(address, ..)| *address == url)
                else {
                    return Err(Failure::CannotConnect(12029));
                };
                if *status == 200 {
                    sink(text.as_bytes(), None).map_err(Failure::Write)?;
                }
                Ok(Response {
                    status: *status,
                    location: (*status / 100 == 3).then(|| (*text).to_owned()),
                })
            },
        );
        (result, folder)
    }

    #[test]
    fn follows_redirects_and_saves_the_file() {
        let (result, _folder) = run(&[
            ("vendor.example/app.exe", 302, "/files/app.exe"),
            (
                "vendor.example/files/app.exe",
                302,
                "https://cdn.example/x?y=1",
            ),
            ("cdn.example/x?y=1", 200, "the installer"),
        ]);
        assert_eq!(fs::read(result.unwrap()).unwrap(), FILE);
    }

    #[test]
    fn names_the_address_that_failed_after_a_redirect() {
        let (result, _folder) =
            run(&[("vendor.example/app.exe", 302, "https://cdn.example/app.exe")]);
        let error = result.unwrap_err();
        assert!(matches!(error.problem, Problem::CannotConnect));
        assert_eq!(error.host, "cdn.example");
        assert!(error.to_string().ends_with("(Windows error 12029)"));
    }

    #[test]
    fn stops_when_asked_and_keeps_nothing() {
        let folder = tempfile::tempdir().unwrap();
        let error = fetch(
            &app(),
            folder.path(),
            &mut |_, _| ControlFlow::Break(()),
            &mut |_, _, sink| {
                sink(FILE, None).map_err(Failure::Write)?;
                unreachable!("the first piece already stops it")
            },
        )
        .unwrap_err();
        assert!(matches!(error.problem, Problem::Cancelled));
        assert_eq!(folder.path().read_dir().unwrap().count(), 0);
    }

    #[test]
    fn a_different_file_is_refused_and_not_kept() {
        let (result, folder) = run(&[("vendor.example/app.exe", 200, "<html>Blocked</html>")]);
        assert!(matches!(result.unwrap_err().problem, Problem::WrongFile(_)));
        assert_eq!(folder.path().read_dir().unwrap().count(), 0);
    }

    #[test]
    fn tells_proxy_sign_in_and_refusal_apart() {
        let problem = |status| {
            run(&[("vendor.example/app.exe", status, "")])
                .0
                .unwrap_err()
                .problem
        };
        assert!(matches!(problem(407), Problem::ProxySignIn));
        assert!(matches!(problem(403), Problem::Refused(403)));
        assert!(matches!(problem(404), Problem::Status(404)));
    }

    #[test]
    fn never_leaves_https_or_loops_forever() {
        for to in [
            "http://vendor.example/app.exe",
            "//cdn.example/app.exe",
            "https://cdn.example:8443/x",
            "https://vendor.example/app.exe",
        ] {
            let (result, _folder) = run(&[("vendor.example/app.exe", 302, to)]);
            assert!(
                matches!(result.unwrap_err().problem, Problem::Other(_)),
                "{to}"
            );
        }
    }

    #[test]
    fn a_file_from_an_earlier_run_is_used_again() {
        let folder = tempfile::tempdir().unwrap();
        let app = app();
        fs::write(folder.path().join(&app.installer.file_name), FILE).unwrap();
        let offline: &mut Get = &mut |_, _, _| Err(Failure::NameNotFound(12007));
        fetch(
            &app,
            folder.path(),
            &mut |_, _| ControlFlow::Continue(()),
            offline,
        )
        .unwrap();
    }

    #[test]
    fn a_bad_mirror_is_followed_by_another_one() {
        let mut app = app();
        // What each mirror sends, and the size it promises.
        let mirrors: [(&[u8], usize); 3] = [(b"the ins", 13), (b"an old file", 11), (FILE, 13)];
        let fetch_with = |app: &App| {
            let folder = tempfile::tempdir().unwrap();
            let mut asked = 0;
            let result = fetch(
                app,
                folder.path(),
                &mut |_, _| ControlFlow::Continue(()),
                &mut |host, _, sink| {
                    if host == "vendor.example" {
                        asked += 1;
                        return Ok(Response {
                            status: 302,
                            location: Some("https://mirror.example/app.exe".into()),
                        });
                    }
                    let (body, size) = mirrors[asked - 1];
                    sink(body, Some(size as u64)).map_err(Failure::Write)?;
                    Ok(Response {
                        status: 200,
                        location: None,
                    })
                },
            );
            (result.map(|file| fs::read(file).unwrap()), asked)
        };
        let (result, asked) = fetch_with(&app);
        assert!(matches!(result.unwrap_err().problem, Problem::Cut));
        assert_eq!(asked, 1);

        app.installer.mirrors = true;
        let (result, asked) = fetch_with(&app);
        assert_eq!(result.unwrap(), FILE);
        assert_eq!(asked, 3);
    }

    #[test]
    fn a_newer_installer_is_not_called_a_blocked_download() {
        let mut app = app();
        app.installer.newest_only = true;
        let problem = |start: &[u8]| {
            let folder = tempfile::tempdir().unwrap();
            let file = folder.path().join("file");
            fs::write(&file, start).unwrap();
            check_file(&app, &file).unwrap_err().problem
        };
        assert!(matches!(problem(MSI), Problem::NewerVersion(_)));
        assert!(matches!(problem(b"<html>"), Problem::WrongFile(_)));
    }
}
