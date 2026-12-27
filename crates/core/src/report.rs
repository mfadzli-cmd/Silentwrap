//! The page an admin can attach to a change request.

use crate::catalog::{App, AppOption, Check};
use crate::commands;
use crate::package::{Audience, Choices};

pub fn html(app: &App, choices: &Choices, options: &[&AppOption]) -> String {
    let tested = if app.is_own() {
        "This is your own installer. Silentwrap hasn't tested it, so try it on a test PC before everyone gets it.".to_owned()
    } else if options.is_empty() {
        format!(
            "Silentwrap installed, detected and uninstalled this exact file on a clean Windows PC on {}.",
            app.tested
        )
    } else {
        format!(
            "Silentwrap installed, detected and uninstalled this exact file on a clean Windows PC on {}, with its usual options. This package also has your own choices, which were not part of that test.",
            app.tested
        )
    };
    let audience = match choices.audience {
        Audience::AlreadyInstalled => "Only PCs that already have the app",
        Audience::Everyone => "Every PC it is assigned to",
    };

    let at_least = app.detect_version();
    let mut rows = vec![
        ("App", format!("{} {}", app.name, app.version)),
        ("Publisher", app.publisher.clone()),
        (
            "Installer",
            if app.is_own() {
                format!("{}, added by you", app.installer.file_name)
            } else {
                app.installer.url.clone()
            },
        ),
        ("SHA-256", app.installer.sha256.clone()),
        ("Installs with", commands::install_line(app, options)),
        (
            "Detected by",
            match app.is_patched() {
                Check::KeyExists(key) => format!("HKEY_LOCAL_MACHINE\\{key}"),
                Check::KeyVersion(key, value) => {
                    format!("HKEY_LOCAL_MACHINE\\{key}, {value} at {at_least} or later")
                }
                Check::FileExists(folder, name) => format!("%ProgramFiles%\\{folder}\\{name}"),
                Check::FileVersion(folder, name) => {
                    format!("%ProgramFiles%\\{folder}\\{name}, version {at_least} or later")
                }
            },
        ),
        ("Which PCs get it", audience.to_owned()),
    ];
    if !choices.extra_args.trim().is_empty() {
        // They can hold a licence key, and this page gets passed around.
        rows.push((
            "Your choice",
            "Extra installer settings, which are only in install.cmd".to_owned(),
        ));
    }
    for option in options {
        rows.push(("Your choice", option.label.clone()));
    }
    let rows: String = rows
        .iter()
        .map(|(name, value)| {
            format!(
                "<tr><th scope=\"row\">{}</th><td>{}</td></tr>\n",
                escape(name),
                escape(value)
            )
        })
        .collect();

    format!(
        "<!doctype html>
<html lang=\"en\">
<head>
<meta charset=\"utf-8\">
<title>{title}</title>
<style>
:root {{ color-scheme: light dark }}
body {{ font: 16px/1.5 \"Segoe UI\", sans-serif; max-width: 860px; margin: 40px auto; padding: 0 20px }}
table {{ border-collapse: collapse; width: 100% }}
th, td {{ text-align: left; vertical-align: top; padding: 8px 12px 8px 0; border-top: 1px solid #8886; overflow-wrap: anywhere }}
th {{ width: 180px }}
</style>
</head>
<body>
<h1>{title}</h1>
<p>{tested}</p>
<table>
{rows}</table>
</body>
</html>
",
        title = escape(&format!("{} {}", app.name, app.version)),
        tested = escape(&tested),
    )
}

fn escape(text: &str) -> String {
    text.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
}
