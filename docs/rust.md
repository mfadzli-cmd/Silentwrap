# The Rust version

This is the next Silentwrap, in development. It has no window yet, and one app so far: Notepad++.

## Try it

You need [Rust](https://rustup.rs).

```text
cargo run -- list
cargo run -- make notepad-plus-plus --for intune
cargo run -- make notepad-plus-plus --for sccm
cargo run -- make notepad-plus-plus --for folder
```

| Option | What it does |
|---|---|
| `--out FOLDER` | Where to save the package. The default is `Packages`. |
| `--file INSTALLER` | Uses an installer you already have. It must be exactly the file in the catalog. |
| `--option ID` | Turns on one of the app's options, as shown by `list`. |
| `--everyone` | Also installs the app on PCs that don't have it. |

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
| `build/Test-RustEndToEnd.ps1` | Installs and uninstalls every catalog app on GitHub's Windows machines |

The version of an installed app is read from the registry, not from the program file. Notepad++ shows why: the 8.9.9.1 program calls itself "8.991" and 8.9.9 calls itself "8.99", so by file version the older one looks newer.

Microsoft doesn't publish the `.intunewin` format. The end-to-end test reads a package made by Microsoft's own tool, and decrypts ours with .NET, to check that they match.
