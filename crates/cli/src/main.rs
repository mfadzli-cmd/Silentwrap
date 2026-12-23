use std::io::{self, IsTerminal, Write};
use std::path::PathBuf;
use std::process::ExitCode;

use clap::{Parser, Subcommand, ValueEnum};
use silentwrap_core::catalog::{App, Catalog};
use silentwrap_core::package::{self, Audience, Choices, Target};
use silentwrap_core::{download, intunewin};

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
            let app = catalog.find(&app).ok_or_else(|| {
                format!("Silentwrap doesn't support '{app}' yet. See: silentwrap list")
            })?;
            let installer = match file {
                Some(file) => file,
                None => get(app)?,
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
        Command::Unpack { package, folder } => {
            intunewin::extract(&package, &folder)?;
            println!("The package is valid. Unpacked to {}", folder.display());
        }
    }
    Ok(())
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
