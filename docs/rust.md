# How Silentwrap works

This page is for the command line, and for people who want to know what happens inside. Silentwrap supports ten apps: 7-Zip, Acrobat Reader, Chrome, KeePassXC, Firefox, Notepad++, PuTTY, VLC, WinZip and Zoom, all 64-bit.

[Using Silentwrap](guide.md) shows it step by step, with pictures.

## Run it from the source

The installer also puts `silentwrap.exe` in `%LOCALAPPDATA%\Programs\Silentwrap`. It takes the same commands as `cargo run --` below. To build Silentwrap yourself, you need [Rust](https://rustup.rs). The window also needs WebView2, which Windows 11 and most Windows 10 PCs already have.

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
| `--option ID` | Turns on one of the app's options, as shown by `list`. Some need a file of yours: `--option licence=C:\Files\WinZip.wzmul`. |
| `--everyone` | Also installs the app on PCs that don't have it. |
| `--no-update` | Uses the app list inside the program, without looking for a newer one. The window takes this too. |

## Your own installer

An app that isn't in the list works too, if you have its `.msi` or `.exe` installer. Choose **Use my own installer** in the window, or run:

```text
cargo run -- wrap "C:\Files\Tool.msi" --for intune
```

Silentwrap reads the name, the version, and how to install, find and uninstall the app from the file itself. `--settings "LICENSEKEY=123"` adds settings for the installer. `--out` and `--everyone` work as above.

- We haven't tested these apps, and the report says so. Try the package on a test PC first.
- A PC with a newer version than your file counts as not patched, as with PuTTY and WinZip below.
- Your settings end up in `install.cmd`, so anyone who can open the package can read them. The report leaves them out.
- An `.msi` that needs other files next to it can't be used.

An `.exe` doesn't say how to find or uninstall its app, but Windows knows once the app is installed. So install it on the PC with Silentwrap first, for all users, then pick the app in the window or name it:

```text
cargo run -- wrap "C:\Files\Setup.exe" --for intune --installed "Tool"
```

- Install the same version that the `.exe` holds. Silentwrap says so if the versions don't look the same.
- It knows the silent switches of installers made with Inno Setup, NSIS and WiX. For others, add them from the vendor's guide with `--switches "/quiet"`, and `--uninstall-switches` if Windows has no silent uninstall command either.
- Some apps don't leave a mark that stays the same between versions. Those can only go to every PC you assign, so use `--everyone`.

## If a download is blocked

`check` tries every address the apps need, without downloading the apps. When `check` or `make` finds one that's blocked, it says how: a name that can't be found, a cut connection, a proxy that wants a password, a refusal, or a certificate this PC doesn't trust. Then it writes the request to send to your security team, with the addresses, the port and the file's SHA-256.

You don't have to wait for them. Download the installer on any PC and pass it with `--file`.

Silentwrap uses the proxy set in Windows and offers it your Windows account. It never asks for a password, so a proxy that only takes a typed one counts as blocked.

## Good to know about some apps

- **Acrobat Reader:** the package updates the 64-bit Reader that has every language (the "MUI" one). It leaves paid Acrobat, the 32-bit Reader and the single-language Reader alone, even though they can use the same program file.
- **Chrome:** Google only offers its newest version. After a release, Silentwrap refuses the new file until the catalog has it too.
- **PuTTY and WinZip:** a PC that already has a newer version than the package counts as not patched. The installer refuses to go back, so that PC shows a failed install and keeps its newer version.
- **VLC:** the download goes to one of many mirrors, so a network that only allows named addresses may block it. Use `--file` there.
- **WinZip:** it needs your own licence. The licence file goes into the package, so anyone who can open the package can read it.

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
| `catalog/sources.json` | Where to look for new versions of them |
| `catalog/public-key.txt` | What Silentwrap checks a new app list against |
| `crates/core` | Everything Silentwrap does |
| `crates/cli` | The command line |
| `crates/app` | The window: a small [Tauri](https://tauri.app) program that shows the pages in `crates/app/ui` |
| `build/Test-RustEndToEnd.ps1` | Installs and uninstalls every catalog app on GitHub's Windows machines |
| `build/Update-Catalog.ps1` | Looks for new versions |
| `build/Build-RustInstaller.ps1` | Makes `SilentwrapSetup.exe` |
| `build/Get-RustReleaseNote.ps1` | Takes a release's notes from the changelog |
| `build/Test-RustInstaller.ps1` | Installs, opens, updates and uninstalls it |
| `build/Test-Window.mjs` | Clicks through the real window there, with a blocked network and without |

Microsoft doesn't publish the `.intunewin` format. The end-to-end test reads a package made by Microsoft's own tool, and decrypts ours with .NET, to check that they match.

## How it knows an app is patched

Each app in the catalog has one of three rules under `detect`, because an older version has to be found in the same place as the newest one:

| Rule | Looks at | For |
|---|---|---|
| `registry` | A version in the registry | Apps that always use the same key |
| `file` | The program's file version | Most `.msi` apps, whose key changes with every version |
| `msi` | The program, then this version's product code | `.msi` apps whose file version isn't a plain number, such as "Release 0.85" |

A file version can be misleading. The Notepad++ 8.9.9.1 program calls itself "8.991" and 8.9.9 calls itself "8.99", so the older one looks newer. That's why every app is tested by updating it from an older version.

## How the catalog stays up to date

Every night, `.github/workflows/nightly.yml` looks for new versions in Microsoft's public winget catalog. It downloads each new installer from the vendor and checks that its SHA-256 is the one winget lists. Then it tests all the apps, each on a Windows machine of its own. The new versions that pass go into one pull request, and merging it puts them in the catalog. Nothing changes without that.

A failed run means that an app didn't pass, new version or not. A new version that only winget or only the vendor has so far gives a warning, and is tried again the next night.

## How a new version reaches you

A change to the catalog on `main` is signed by `.github/workflows/publish-catalog.yml` and put on the `catalog` branch. Silentwrap gets it from there, over https from `raw.githubusercontent.com`, when the window opens and before `list` and `make`.

The list decides what runs as SYSTEM on your PCs, so Silentwrap uses it only if the signature is right, and never goes back to an older one. If that address is blocked, Silentwrap says so and uses the last list it has.

The private key is only in this repository's secret `CATALOG_KEY`. It can't be read back. To replace it, make a new Ed25519 key, save the private half there (PKCS #8, as base64) and the public half in `catalog/public-key.txt`. Copies of Silentwrap from before that keep the last list they have, and need the new release to get newer ones.
