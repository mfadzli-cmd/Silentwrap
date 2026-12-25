//! Checks the addresses the chosen apps need, and writes the request that asks
//! a security team to allow them.

use std::fmt::Write;
use std::thread;

use crate::catalog::App;
use crate::download::{DownloadError, Problem, split};
use crate::http::{Client, Failure, Response};
use crate::updates;

/// One address that has to be reachable, always over https on port 443.
#[derive(Debug)]
pub struct Address {
    pub host: String,
    /// The names of the apps that need it.
    pub needed_for: Vec<String>,
    pub result: Result<(), DownloadError>,
}

/// Tries every address the apps and the app list need, without downloading the apps.
pub fn check(apps: &[&App]) -> Vec<Address> {
    let client = Client::default();
    check_with(apps, &|host, path| client.get(host, path, None))
}

type Get<'a> = dyn Fn(&str, &str) -> Result<Response, Failure> + Sync + 'a;

fn check_with(apps: &[&App], get: &Get) -> Vec<Address> {
    // (host, path, apps). The path is the installer's where that is known.
    let mut wanted: Vec<(&str, &str, Vec<String>)> = Vec::new();
    for app in apps {
        let first = split(&app.installer.url).ok();
        for host in &app.installer.hosts {
            let path = match first {
                Some((h, path)) if h == host => path,
                _ => "/",
            };
            match wanted.iter_mut().find(|(h, ..)| h == host) {
                Some((_, known, names)) => {
                    names.push(app.name.clone());
                    if *known == "/" {
                        *known = path;
                    }
                }
                None => wanted.push((host, path, vec![app.name.clone()])),
            }
        }
    }

    wanted.push((
        updates::HOST,
        updates::PATH,
        vec!["New app versions".to_owned()],
    ));

    thread::scope(|scope| {
        let running: Vec<_> = wanted
            .into_iter()
            .map(|(host, path, needed_for)| {
                scope.spawn(move || Address {
                    host: host.to_owned(),
                    needed_for,
                    result: reach(host, path, get),
                })
            })
            .collect();
        running
            .into_iter()
            .map(|t| t.join().expect("checking an address doesn't panic"))
            .collect()
    })
}

fn reach(host: &str, path: &str, get: &Get) -> Result<(), DownloadError> {
    let answer = get(host, path).map_err(|failure| DownloadError::from_failure(failure, host))?;
    let problem = match answer.status {
        407 => Problem::ProxySignIn,
        // A download server often refuses its own front page, so a refusal
        // only means something for the installer's address.
        status @ (403 | 451) if path != "/" => Problem::Refused(status),
        _ => return Ok(()),
    };
    Err(DownloadError {
        problem,
        host: host.to_owned(),
        code: None,
    })
}

/// The text to send to a security team. `apps` are the ones that need the
/// blocked addresses, and `problems` says what happened, for their logs.
pub fn request(apps: &[&App], problems: &[&DownloadError]) -> String {
    let now = jiff::ZonedDateTime::now()
        .strftime("%-d %b %Y %H:%M %:z")
        .to_string();
    request_at(apps, problems, &now)
}

fn request_at(apps: &[&App], problems: &[&DownloadError], now: &str) -> String {
    let names: Vec<_> = apps.iter().map(|a| a.name.as_str()).collect();
    let mut hosts: Vec<&str> = Vec::new();
    let needed = apps.iter().flat_map(|a| &a.installer.hosts);
    for host in needed.chain(problems.iter().map(|p| &p.host)) {
        if !hosts.contains(&host.as_str()) {
            hosts.push(host);
        }
    }

    let mut text = if names.is_empty() {
        "Please allow this download, so we hear about new app versions to patch.\n\n".to_owned()
    } else {
        format!(
            "Please allow these downloads so we can patch {}.\n\n",
            names.join(", ")
        )
    };
    list(&mut text, "Addresses:", &hosts);
    let mirrored: Vec<_> = apps
        .iter()
        .filter(|a| a.installer.mirrors)
        .map(|a| a.name.as_str())
        .collect();
    if !mirrored.is_empty() {
        let _ = writeln!(
            text,
            "{:<12}and the mirror it is sent on to, for {}. It changes, so sending us the file can be easier.",
            "",
            mirrored.join(", ")
        );
    }
    text.push_str("Port:       443 (HTTPS), outbound\n");
    text.push_str("Needed by:  only the PC that runs Silentwrap\n");
    let what: Vec<_> = problems.iter().map(|p| p.to_string()).collect();
    let what: Vec<_> = what.iter().map(String::as_str).collect();
    list(&mut text, "Problem:", &what);
    let _ = writeln!(text, "Seen at:    {now}");

    if problems
        .iter()
        .any(|p| matches!(p.problem, Problem::Certificate))
    {
        text.push_str(
            "\nPlease leave these addresses out of security inspection, or make this PC trust the inspection certificate.\n",
        );
    }

    if apps.is_empty() {
        return text;
    }
    text.push_str("\nIf they can't be allowed, please download these files and send them to us:\n");
    for app in apps {
        let _ = write!(
            text,
            "\n{} {}\n{}\nSHA-256: {}\n",
            app.name, app.version, app.installer.url, app.installer.sha256
        );
    }
    text
}

/// "Label:      first", with the others lined up below it.
fn list(text: &mut String, label: &str, items: &[&str]) {
    for (i, item) in items.iter().enumerate() {
        let label = if i == 0 { label } else { "" };
        let _ = writeln!(text, "{label:<12}{item}");
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn answer(status: u16) -> Result<Response, Failure> {
        Ok(Response {
            status,
            location: None,
        })
    }

    #[test]
    fn asks_each_address_once_and_names_the_apps_that_need_it() {
        let app = App::sample();
        let mut other = app.clone();
        other.name = "Other".into();
        other.installer.url = "https://other.example/a.exe".into();
        other.installer.hosts = vec!["other.example".into(), "github.com".into()];

        let results = check_with(&[&app, &other], &|host, path| match host {
            "other.example" => Err(Failure::NameNotFound(12007)),
            // The front page of a download server.
            "release-assets.githubusercontent.com" => {
                assert_eq!(path, "/");
                answer(403)
            }
            updates::HOST => {
                assert_eq!(path, updates::PATH);
                answer(200)
            }
            _ => {
                assert!(path.ends_with(".exe"));
                answer(302)
            }
        });
        let summary: Vec<_> = results
            .iter()
            .map(|a| (a.host.as_str(), a.needed_for.join("+"), a.result.is_ok()))
            .collect();
        assert_eq!(
            summary,
            [
                ("github.com", "Notepad+++Other".into(), true),
                (
                    "release-assets.githubusercontent.com",
                    "Notepad++".into(),
                    true
                ),
                ("other.example", "Other".into(), false),
                ("raw.githubusercontent.com", "New app versions".into(), true),
            ]
        );
    }

    #[test]
    fn a_refused_installer_or_a_proxy_sign_in_is_a_problem() {
        let app = &App::sample();
        let refused = check_with(&[app], &|_, _| answer(403));
        assert!(matches!(
            refused[0].result.as_ref().unwrap_err().problem,
            Problem::Refused(403)
        ));
        let sign_in = check_with(&[app], &|_, _| answer(407));
        assert!(sign_in.iter().all(|a| a.result.is_err()));
    }

    #[test]
    fn the_request_has_what_a_security_team_needs() {
        let app = &App::sample();
        let problem = DownloadError {
            problem: Problem::CannotConnect,
            host: "new-cdn.example".into(),
            code: Some(12029),
        };
        let text = request_at(&[app], &[&problem], "23 Dec 2026 14:20 +08:00");
        assert_eq!(
            text,
            "Please allow these downloads so we can patch Notepad++.

Addresses:  github.com
            release-assets.githubusercontent.com
            new-cdn.example
Port:       443 (HTTPS), outbound
Needed by:  only the PC that runs Silentwrap
Problem:    The connection to new-cdn.example (port 443) looks blocked. A firewall or proxy usually causes this. (Windows error 12029)
Seen at:    23 Dec 2026 14:20 +08:00

If they can't be allowed, please download these files and send them to us:

Notepad++ 8.9.9.1
https://github.com/notepad-plus-plus/notepad-plus-plus/releases/download/v8.9.9.1/npp.8.9.9.1.Installer.x64.exe
SHA-256: ce3267f5c4e7e42f847e00f4b20234da6150647203033cdde34a69593efc3152
"
        );
    }

    #[test]
    fn the_app_list_can_be_the_only_thing_blocked() {
        let problem = DownloadError {
            problem: Problem::Refused(403),
            host: updates::HOST.into(),
            code: None,
        };
        let text = request_at(&[], &[&problem], "now");
        assert!(text.starts_with("Please allow this download, so"));
        assert!(text.contains("Addresses:  raw.githubusercontent.com\n"));
        assert!(text.ends_with("Seen at:    now\n"));
    }

    #[test]
    fn an_untrusted_certificate_asks_to_skip_inspection() {
        let app = &App::sample();
        let problem = DownloadError {
            problem: Problem::Certificate,
            host: "github.com".into(),
            code: Some(12175),
        };
        assert!(request_at(&[app], &[&problem], "now").contains("security inspection, or"));
    }
}
