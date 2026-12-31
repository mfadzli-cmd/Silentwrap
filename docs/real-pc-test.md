# The test on a real PC

GitHub's Windows machines test almost everything on every change. This list covers what they can't. It takes about an hour, and needs a Windows 10 or 11 PC. An Intune test tenant or an SCCM lab makes it complete.

**As a new user**

1. Download `SilentwrapSetup.exe` and open it. Windows may warn that it isn't signed. It must not ask for administrator permission.
2. Open Silentwrap from the Start menu. No black window should appear. Switch Windows between light and dark: the window follows.
3. Pick Notepad++ and VLC, set an option, and export for Intune with **Browse** to choose the folder. Both packages must be ready.
4. Drop an `.msi` of your own on the first page, then an `.exe`. Make both packages.
5. Do steps 3 and 4 again with only the keyboard, and once with Narrator on.
6. If you can, do step 3 on a company network with a proxy.

**In Intune**

7. Put Notepad++ into Intune with the values from Silentwrap. Every name must match the form.
8. Assign it to a test PC with an older Notepad++. It must update, and Intune must say it's installed.
9. Assign it to a test PC without Notepad++. Nothing must be installed, and Intune must say "Not applicable".
10. Uninstall it from Intune.

**In SCCM**

11. Export for SCCM, copy `Source` to a share and run `Create-Application.ps1`. It must create the application with its detection rule and requirement.
12. Deploy it to the same two test PCs. The result must be the same as in Intune.

**At the end**

13. Uninstall Silentwrap from Windows Settings. Your packages must still be there.
