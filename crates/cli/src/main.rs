use std::collections::BTreeMap;
use std::io::{self, IsTerminal, Write};
use std::ops::ControlFlow;
use std::path::{Path, PathBuf};
use std::process::ExitCode;

use clap::{Parser, Subcommand, ValueEnum};
use silentwrap_core::catalog::{App, Catalog};
use silentwrap_core::exe::Switches;
use silentwrap_core::own::{self, Own};
use silentwrap_core::package::{self, Audience, Choices, Target};
use silentwrap_core::{download, exe, intunewin, network, updates};

/// Patch the apps Windows Update doesn't, with Intune, SCCM or any other tool.
#[derive(Parser)]
#[command(name = "silentwrap", version)]
struct Cli {
    /// Use the app list inside this program, without looking for a newer one
    #[arg(long, global = true)]
    no_update: bool,
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    /// Show the supported apps and their options
    List,
    /// Download an app and make its package
    Make {
        /// The app's id, from "silentwrap list"
        app: String,
        /// Where you deploy
        #[arg(long = "for", value_enum)]
        target: To,
        /// The folder to save the package in
        #[arg(long, default_value = "Packages")]
        out: PathBuf,
        /// Use an installer you already have instead of downloading it
        #[arg(long)]
        file: Option<PathBuf>,
        /// Turn on one of the app's options. Can be used more than once.
        /// Options that need a file of yours take ID=FILE
        #[arg(long = "option", value_name = "ID")]
        options: Vec<String>,
        /// Also install the app on PCs that don't have it
        #[arg(long)]
        everyone: bool,
    },
    /// Make a package from your own .msi or .exe, for an app that isn't in the list
    Wrap {
        /// The installer
        file: PathBuf,
        /// For an .exe: the app that it installed on this PC, by a part of its name
        #[arg(long, value_name = "NAME")]
        installed: Option<String>,
        /// For an .exe: the switches that make it silent, if Silentwrap doesn't know them
        #[arg(long, default_value = "", allow_hyphen_values = true)]
        switches: String,
        /// For an .exe: the same for its uninstaller, if Windows doesn't know them either
        #[arg(long, default_value = "", allow_hyphen_values = true)]
        uninstall_switches: String,
        /// Where you deploy
        #[arg(long = "for", value_enum)]
        target: To,
        /// The folder to save the package in
        #[arg(long, default_value = "Packages")]
        out: PathBuf,
        /// Also install the app on PCs that don't have it
        #[arg(long)]
        everyone: bool,
        /// More settings for the installer, such as LICENSEKEY=123
        #[arg(long, default_value = "")]
        settings: String,
    },
    /// Check that this PC can reach every address the apps need
    Check {
        /// Ids of the apps to check. Without any, checks all of them
        apps: Vec<String>,
    },
    /// Check an .intunewin file and unpack it
    Unpack { package: PathBuf, folder: PathBuf },
}

#[derive(Clone, Copy, ValueEnum)]
enum To {
    Intune,
    Sccm,
    /// The installer and its commands, for any other tool
    Folder,
}

impl From<To> for Target {
    fn from(to: To) -> Self {
        match to {
            To::Intune => Self::Intune,
            To::Sccm => Self::Sccm,
            To::Folder => Self::Folder,
        }
    }
}

fn main() -> ExitCode {
    let cli = Cli::parse();
    match run(cli.command, cli.no_update) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("{e}");
            ExitCode::FAILURE
        }
    }
}

fn run(command: Command, no_update: bool) -> Result<(), Box<dyn std::error::Error>> {
    let catalog = match command {
        _ if no_update => Catalog::built_in(),
        Command::List | Command::Make { .. } => newest_list(),
        _ => updates::saved(&updates::folder()),
    };
    match command {
        Command::List => {
            for app in &catalog.apps {
                println!(
                    "{:<24}{} {} (tested {})",
                    app.id, app.name, app.version, app.tested
                );
                for option in &app.options {
                    let value = if option.file.is_some() { "=FILE" } else { "" };
                    let id = format!("{}{value}", option.id);
                    println!("{:<24}  --option {id:<21}{}", "", option.label);
                }
            }
        }
        Command::Make {
            app,
            target,
            out,
            file,
            options,
            everyone,
        } => {
            let app = find(&catalog, &app)?;
            let installer = match file {
                Some(file) => file,
                None => get(app).map_err(|e| explain(app, &e))?,
            };
            let mut files = BTreeMap::new();
            let options = options
                .into_iter()
                .map(|option| match option.split_once('=') {
                    Some((id, file)) => {
                        files.insert(id.to_owned(), PathBuf::from(file));
                        id.to_owned()
                    }
                    None => option,
                })
                .collect();
            let choices = Choices {
                options,
                files,
                audience: audience(everyone),
                ..Choices::default()
            };
            let folder = package::make(app, &choices, &installer, target.into(), &out)?;
            ready(app, &folder);
        }
        Command::Wrap {
            file,
            installed,
            switches,
            uninstall_switches,
            target,
            out,
            everyone,
            settings,
        } => {
            let switches = Switches {
                install: switches,
                uninstall: uninstall_switches,
            };
            let Own { app, file, note } = match is_exe(&file) {
                true => read_exe(&file, installed.as_deref(), &switches)?,
                false => own::read(&file)?,
            };
            let choices = Choices {
                audience: audience(everyone),
                extra_args: settings,
                ..Choices::default()
            };
            let folder = package::make(&app, &choices, &file, target.into(), &out)?;
            ready(&app, &folder);
            println!("Silentwrap hasn't tested this app. Try it on a test PC first.");
            if let Some(note) = note {
                println!("{note}");
            }
        }
        Command::Check { apps } => check(&catalog, &apps)?,
        Command::Unpack { package, folder } => {
            intunewin::extract(&package, &folder)?;
            println!("The package is valid. Unpacked to {}", folder.display());
        }
    }
    Ok(())
}

fn is_exe(file: &Path) -> bool {
    file.extension()
        .is_some_and(|extension| extension.eq_ignore_ascii_case("exe"))
}

fn read_exe(file: &Path, name: Option<&str>, switches: &Switches) -> Result<Own, String> {
    let exe = exe::open(file)?;
    let name = name.ok_or("An .exe doesn't say how to find or uninstall its app. Install it on this PC, then name the app: --installed \"Its name\"")?;
    let apps = exe::installed(&exe);
    let wanted = name.to_lowercase();
    let found: Vec<_> = apps
        .iter()
        .filter(|app| app.name.to_lowercase().contains(&wanted))
        .collect();
    let exact = found.iter().find(|app| app.name.to_lowercase() == wanted);
    match (exact, &found[..]) {
        (Some(app), _) | (None, [app]) => exe::read(&exe, app, switches),
        (None, []) => Err(format!(
            "No app on this PC has '{name}' in its name. It has to be installed for everyone, not for one account."
        )),
        (None, several) => {
            let names: Vec<_> = several.iter().map(|app| app.name.as_str()).collect();
            Err(format!(
                "Which one is it? Use the whole name:\n  {}",
                names.join("\n  ")
            ))
        }
    }
}

fn audience(everyone: bool) -> Audience {
    if everyone {
        Audience::Everyone
    } else {
        Audience::AlreadyInstalled
    }
}

fn ready(app: &App, folder: &Path) {
    println!(
        "{} {} is ready in {}",
        app.name,
        app.version,
        folder.display()
    );
}

/// Looks for a newer app list. Without one, the list on this PC still works.
fn newest_list() -> Catalog {
    let folder = updates::folder();
    let problem = updates::update(&folder).err();
    let catalog = updates::saved(&folder);
    if let Some(problem) = problem {
        eprintln!(
            "Using the app list from {}, because the newest one couldn't be downloaded. {problem}\n",
            catalog.day()
        );
    }
    catalog
}

fn find<'a>(catalog: &'a Catalog, id: &str) -> Result<&'a App, String> {
    catalog
        .find(id)
        .ok_or_else(|| format!("Silentwrap doesn't support '{id}' yet. See: silentwrap list"))
}

/// What happened, and the two ways on when the network could be the cause.
fn explain(app: &App, error: &download::DownloadError) -> String {
    if !error.may_be_blocked() {
        return error.to_string();
    }
    format!(
        "{error}\n\nYou can:\n\n\
         1. Download it yourself, on any PC, and run the same command with --file:\n   {}\n\n\
         2. Send this to your security team:\n\n{}",
        app.installer.url,
        network::request(&[app], &[error])
    )
}

fn check(catalog: &Catalog, ids: &[String]) -> Result<(), String> {
    let apps: Vec<&App> = if ids.is_empty() {
        catalog.apps.iter().collect()
    } else {
        ids.iter()
            .map(|id| find(catalog, id))
            .collect::<Result<_, _>>()?
    };
    let addresses = network::check(&apps);
    let mut problems = Vec::new();
    for address in &addresses {
        let needed_for = address.needed_for.join(", ");
        match &address.result {
            Ok(()) => println!("OK       {}  ({needed_for})", address.host),
            Err(e) => {
                println!("Problem  {}  ({needed_for})\n         {e}", address.host);
                problems.push(e);
            }
        }
    }
    if problems.is_empty() {
        println!("\nThis PC can reach every address.");
        return Ok(());
    }
    let blocked: Vec<_> = problems
        .iter()
        .copied()
        .filter(|e| e.may_be_blocked())
        .collect();
    if !blocked.is_empty() {
        let affected: Vec<_> = apps
            .into_iter()
            .filter(|app| {
                blocked
                    .iter()
                    .any(|e| app.installer.hosts.contains(&e.host))
            })
            .collect();
        println!(
            "\nSend this to your security team:\n\n{}",
            network::request(&affected, &blocked)
        );
    }
    Err(format!(
        "{} of {} addresses had a problem.",
        problems.len(),
        addresses.len()
    ))
}

fn get(app: &App) -> Result<PathBuf, download::DownloadError> {
    let terminal = io::stderr().is_terminal();
    let mut shown = None;
    let result = download::download(app, &download::folder(), &mut |done, size| {
        let percent = size.filter(|&s| s > 0).map(|s| done * 100 / s);
        if terminal && percent.is_some() && percent != shown {
            shown = percent;
            eprint!(
                "\rDownloading {} {}: {}%",
                app.name,
                app.version,
                percent.unwrap_or(0)
            );
            let _ = io::stderr().flush();
        }
        ControlFlow::Continue(())
    });
    if shown.is_some() {
        eprintln!();
    }
    result
}
