# Contributing to Silentwrap

Thanks for helping. Silentwrap promises that every version in its app list was really installed, updated and uninstalled, so contributions are judged by one question first: does this keep that promise?

## Ways to help

- **Request an app** with the [app request](https://github.com/mfadzli-cmd/Silentwrap/issues/new?template=app-request.yml) template.
- **Report a bug** with the [bug report](https://github.com/mfadzli-cmd/Silentwrap/issues/new?template=bug-report.yml) template.
- **Tell us how a package did** in a real Intune or SCCM. Our tests can't cover those.
- **Improve the guide.** If something confused you, it will confuse the next person too.

For a security problem, follow [SECURITY.md](SECURITY.md) and don't open a public issue.

## Set up

You need [Rust](https://rustup.rs) and Git. [How it's put together](docs/rust.md#how-its-put-together) says what is where.

```text
cargo test
cargo clippy --all-targets
cargo run -- list
cargo run --package silentwrap-app
```

`build/Test-RustEndToEnd.ps1`, `build/Test-Window.mjs` and `build/Test-RustInstaller.ps1` install and uninstall real apps **on the machine they run on**. They only run where `SILENTWRAP_DISPOSABLE_MACHINE` is 1, such as GitHub's machines. Don't set it on your own PC.

## Add an app

Add it to `catalog/catalog.json`, to `catalog/sources.json`, and if you can, an older version to `$OlderInstaller` in `build/Test-RustEndToEnd.ps1`. The app needs:

- a 64-bit installer at the vendor's own https address, that anyone may download
- silent switches that the vendor documents
- something that shows its version in the same place in every version: see [How it knows an app is patched](docs/rust.md#how-it-knows-an-app-is-patched)

The pull request's checks install, update and uninstall it. Nothing goes in without that.

The PowerShell version has [its own page](docs/powershell-development.md).

## Pull requests

- Keep each pull request to one change, and describe what you tested and where.
- All checks must pass. They install and uninstall real apps, so they take about 25 minutes.
- Add a line to the `CHANGELOG.md` section at the top for anything a user would notice.

## Releasing

For maintainers:

1. Go through [the test on a real PC](docs/real-pc-test.md).
2. Set the version in `Cargo.toml`, run `cargo check` to update `Cargo.lock`, and put the version and the date in the top heading of `CHANGELOG.md`, such as `## 0.2.0 (2027-01-04)`. Merge that to `main`.
3. Run the **Release** workflow on `main`. It builds and tests the installer, then publishes it with that part of the changelog as its notes. Nothing else publishes a release.

By contributing, you agree that your contribution is licensed under the [MIT licence](LICENSE).
