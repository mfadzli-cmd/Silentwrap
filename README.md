# Silentwrap

[![Tests](https://github.com/mfadzli-cmd/Silentwrap/actions/workflows/rust.yml/badge.svg)](https://github.com/mfadzli-cmd/Silentwrap/actions/workflows/rust.yml)
[![Nightly app test](https://github.com/mfadzli-cmd/Silentwrap/actions/workflows/nightly.yml/badge.svg)](https://github.com/mfadzli-cmd/Silentwrap/actions/workflows/nightly.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

**Patch the apps Windows Update doesn't.**

Windows Update keeps Windows and Office up to date, but not Chrome, 7-Zip or Acrobat Reader. Silentwrap makes ready-to-deploy packages for apps like those, for Intune, SCCM or any other tool. It's free and open source, and needs no account or key.

![Silentwrap's list of supported apps, each with its newest version and the day it was tested](docs/images/guide-pick.png)

## Get started

1. Download **[SilentwrapSetup.exe](https://github.com/mfadzli-cmd/Silentwrap/releases/latest/download/SilentwrapSetup.exe)** and open it. It installs for you only, without administrator rights. It isn't signed yet, so Windows may warn you: choose **More info**, then **Run anyway**.
2. **Pick apps.** Choose from the list, or use your own `.msi` or `.exe`.
3. **Set options.** The usual choices are already made. By default, only PCs that already have the app get it.
4. **Export** for Intune, SCCM or something else, and try the package on a few test PCs.

[The guide](docs/guide.md) shows every step with pictures.

## Supported apps

7-Zip, Adobe Acrobat Reader, Google Chrome, KeePassXC, Mozilla Firefox, Notepad++, PuTTY, VLC, WinZip and Zoom. All are the 64-bit versions.

Is yours missing? [Request it](https://github.com/mfadzli-cmd/Silentwrap/issues/new?template=app-request.yml).

## Why you can trust a package

- **Every version is tested before it's in the list.** It is installed, updated from an older version and uninstalled on a Windows machine, with the same commands your PCs will run.
- **The installer comes from the vendor**, and Silentwrap only uses it if it's exactly the file we tested.
- **You can read what runs.** A package holds the vendor's installer and two short batch files.
- **The app list is signed**, and Silentwrap refuses one that isn't.
- **It sends nothing** about you or your PCs.

## When a download is blocked

Silentwrap tells you which address and port your network blocks, and writes the request for your security team. You can also finish with a file that someone else downloads for you.

![A blocked download, with a request to copy and a place to drop the file](docs/images/guide-blocked.png)

## What it doesn't do

- It doesn't upload to Intune or deploy anything. You stay in control of who gets what.
- It doesn't watch your PCs or update them by itself. When an app has a new version, make a new package.
- It hasn't been tested with every Intune or SCCM setup, so start with test PCs. Please [tell us](https://github.com/mfadzli-cmd/Silentwrap/issues/new?template=bug-report.yml) if something doesn't work.

## Learn more

- [The guide](docs/guide.md)
- [The command line, and how Silentwrap works](docs/rust.md)
- [Contributing](CONTRIBUTING.md) and [security](SECURITY.md)
- [The PowerShell version](docs/powershell-version.md), which came before this one

## License

[MIT](LICENSE). The apps belong to their vendors, and their own licences apply.
