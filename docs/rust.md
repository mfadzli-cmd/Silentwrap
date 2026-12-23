# The Rust version

This is the next Silentwrap, in development. It has one app so far: Notepad++.

## Try it

You need [Rust](https://rustup.rs). The window also needs WebView2, which Windows 11 and most Windows 10 PCs already have.

```text
cargo run --package silentwrap-app
```

That opens the window. The same things work from the command line:

```text
cargo run -- list
cargo run -- make notepad-plus-plus --for intune
cargo run -- make notepad-plus-plus --for sccm
cargo run -- make notepad-plus-plus --for folder
cargo run -- check
```

| Option | What it does |
|---|---|
| `--out FOLDER` | Where to save the package. The default is `Packages`. |
| `--file INSTALLER` | Uses an installer you already have. It must be exactly the file in the catalog. |
| `--option ID` | Turns on one of the app's options, as shown by `list`. |
| `--everyone` | Also installs the app on PCs that don't have it. |

## If a download is blocked

`check` tries every address the apps need, without downloading the apps. When `check` or `make` finds one that's blocked, it says how: a name that can't be found, a cut connection, a proxy that wants a password, a refusal, or a certificate this PC doesn't trust. Then it writes the request to send to your security team, with the addresses, the port and the file's SHA-256.

You don't have to wait for them. Download the installer on any PC and pass it with `--file`.

Silentwrap uses the proxy set in Windows and offers it your Windows account. It never asks for a password, so a proxy that only takes a typed one counts as blocked.

## What a package holds

The vendor's installer, `install.cmd` and `uninstall.cmd`. Open the two batch files to see exactly what will run.

- **Intune:** these are inside the `.intunewin` file. `intune-settings.txt` has the values to copy, including the detection and requirement rules.
- **SCCM:** copy the `Source` folder to a file share, then run `Create-Application.ps1`. It creates the application but doesn't deploy it.
- **Anything else:** use the plain folder.

`report.html` says what was tested, for a change request.

## How it's put together

| Part | What it holds |
|---|---|
| `catalog/catalog.json` | The supported apps |
| `crates/core` | Everything Silentwrap does |
| `crates/cli` | The command line |
| `crates/app` | The window: a small [Tauri](https://tauri.app) program that shows the pages in `crates/app/ui` |
| `build/Test-RustEndToEnd.ps1` | Installs and uninstalls every catalog app on GitHub's Windows machines |
| `build/Test-Window.mjs` | Clicks through the real window there, with a blocked network and without |

The version of an installed app is read from the registry, not from the program file. Notepad++ shows why: the 8.9.9.1 program calls itself "8.991" and 8.9.9 calls itself "8.99", so by file version the older one looks newer.

Microsoft doesn't publish the `.intunewin` format. The end-to-end test reads a package made by Microsoft's own tool, and decrypts ours with .NET, to check that they match.
