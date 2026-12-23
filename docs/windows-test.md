# The Windows test before a release

GitHub's Windows machines test almost everything on every change: the installer, the window, and real installs of real apps. They can't run Windows Sandbox. This list covers what is left. It takes about 30 minutes on a Windows 10 or 11 **Pro, Enterprise or Education** PC.

## As a new user

1. Get `SilentwrapSetup.exe`: from the release, or from the newest green CI run on `main` (**Installer and window**, artifact `installer-and-screenshots`). Open it.
   - Windows may show "Windows protected your PC", because the installer isn't signed. **More info**, then **Run anyway**.
   - It must not ask for administrator permission.
2. Open Silentwrap from the Start menu. No black console window should stay open.
3. On Home, read **Is this PC ready?** If Windows Sandbox is off, click **Turn on Windows Sandbox**, say yes to Windows, and restart when the other window says Done. After the restart it must say **This PC is ready**.
4. **Package a common app**: choose VLC, **Download and package**, then **Package and test**. Windows Sandbox opens and closes by itself, and the result is **Passed**.
5. **Next: add it to Intune**: follow the steps in a test tenant. Check that every field name matches the form, and that the app installs on a test device.
6. **Package my own installer**: use `vlc-3.0.24-win64.exe` from videolan.org. It must find version 3.0.24 and pass.
7. **Find apps to update**: compare a few versions with Apps & features.
8. Optional, with your own AI key: save it under **AI assist**, then **Test connection**.
9. Uninstall Silentwrap from Windows Settings. It asks whether to delete your settings, and your packages stay.

## For maintainers

Run the Sandbox smoke test in Windows PowerShell 5.1 and in PowerShell 7. Every installer must pass. Keep the `summary.md` it writes.

```powershell
./build/Invoke-SandboxSmokeTest.ps1 -ExamplesPath .\docs\examples
```
