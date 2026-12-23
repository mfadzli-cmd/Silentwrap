use std::io::{self, IsTerminal, Write};
use std::path::PathBuf;
use std::process::ExitCode;

use clap::{Parser, Subcommand, ValueEnum};
use silentwrap_core::catalog::{App, Catalog};
use silentwrap_core::package::{self, Audience, Choices, Target};
use silentwrap_core::{download, intunewin, network};

/// Patch the apps Windows Update doesn't, with Intune, SCCM or any other tool.
#[derive(Parser)]
#[command(version)]
struct Cli {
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
        /// Turn on one of the app's options. Can be used more than once
        #[arg(long = "option", value_name = "ID")]
        options: Vec<String>,
        /// Also install the app on PCs that don't have it
        #[arg(long)]
        everyone: bool,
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

fn main() -> ExitCode {
    match run(Cli::parse().command) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("{e}");
            ExitCode::FAILURE
        }
    }
}

fn run(command: Command) -> Result<(), Box<dyn std::error::Error>> {
    let catalog = Catalog::built_in();
    match command {
        Command::List => {
            for app in &catalog.apps {
                println!(
                    "{:<24}{} {} (tested {})",
                    app.id, app.name, app.version, app.tested
                );
                for option in &app.options {
                    println!("{:<24}  --option {:<16}{}", "", option.id, option.label);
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
            let choices = Choices {
                options,
                audience: if everyone {
                    Audience::Everyone
                } else {
                    Audience::AlreadyInstalled
                },
            };
            let target = match target {
                To::Intune => Target::Intune,
                To::Sccm => Target::Sccm,
                To::Folder => Target::Folder,
            };
            let folder = package::make(app, &choices, &installer, target, &out)?;
            println!(
                "{} {} is ready in {}",
                app.name,
                app.version,
                folder.display()
            );
        }
        Command::Check { apps } => check(&catalog, &apps)?,
        Command::Unpack { package, folder } => {
            intunewin::extract(&package, &folder)?;
            println!("The package is valid. Unpacked to {}", folder.display());
        }
    }
    Ok(())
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
    let result = download::download(app, &download_folder(), &mut |done, size| {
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
    });
    if shown.is_some() {
        eprintln!();
    }
    result
}

/// Installers are kept here, so making a second package doesn't download again.
fn download_folder() -> PathBuf {
    std::env::var_os("LOCALAPPDATA")
        .map_or_else(std::env::temp_dir, PathBuf::from)
        .join("Silentwrap")
        .join("Downloads")
}
