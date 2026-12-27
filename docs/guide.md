# Using Silentwrap

Silentwrap patches the apps Windows Update doesn't. You pick the apps, and it makes files that Intune, SCCM or any other tool can deploy. It never deploys anything itself.

> This guide is for the new Silentwrap, which isn't released yet. Until then, [build it yourself](rust.md#try-it).

## Install it

1. Download **SilentwrapSetup.exe** from this repository's Releases page and open it. It installs for you only, so you don't need to be an administrator.
2. The installer isn't signed yet, so Windows may say "Windows protected your PC". Check that you got the file from this repository, then choose **More info** and **Run anyway**.
3. Open **Silentwrap** from the Start menu.

You need 64-bit Windows 10 or 11. Only the PC you make packages on needs Silentwrap. The PCs you patch don't.

## 1. Pick apps

![The list of supported apps, each with its newest version and the day we tested it](images/guide-pick.png)

Tick the apps you want to patch. We have installed, updated and uninstalled every version in this list on a Windows machine.

An app isn't there? **Request an app**, or see [Use your own installer](#use-your-own-installer).

## 2. Set options

![The options for Notepad++, with the command that will run](images/guide-options.png)

The usual choices are already made, so you can go straight on. What you can change:

- **Which PCs get it.** By default, only PCs that already have the app, so you patch it and nobody gets a new app.
- **The app's own options**, such as leaving out the desktop shortcut or adding your WinZip licence file.

You see the exact command that will run on each PC.

## 3. Export

![The choice between Intune, SCCM and something else](images/guide-export.png)

Choose where you deploy, then **Make package**. Silentwrap downloads the installer from the vendor and checks that it's the same file we tested.

**Intune.** Go to **Apps > Windows > Add**, choose **Windows app (Win32)** and upload the `.intunewin` file. Then copy each value from Silentwrap.

![The values to copy into Intune](images/guide-ready.png)

**SCCM.** Copy the `Source` folder to a file share that SCCM can read. Read `Create-Application.ps1`, then run it on a PC with the SCCM console. It creates the application and doesn't deploy it.

**Something else.** Have your tool run `install.cmd` as an administrator or as SYSTEM.

Every package comes with `report.html`, which says what was tested. You can attach it to a change request.

**Try each package on a few test PCs before everyone gets it.**

## If a download is blocked

![A blocked download, with a request for the security team and a place for a file you already have](images/guide-blocked.png)

Company networks often block downloads. Silentwrap then shows which address and port it needs, and gives you two ways on:

- **Ask for access.** Copy the request and send it to your security team.
- **Use a file you already have.** Someone else downloads it, and you drop it on the window. Silentwrap checks that it's the right one.

To see what's blocked before you start, choose **Check my network**.

## Use your own installer

Choose **Use my own installer**, or drop the file on the first page. We haven't tested these apps, so be extra careful with your own test.

- **`.msi`:** Silentwrap reads everything it needs from the file.
- **`.exe`:** install it on your PC first, for all users. Then pick the app from the list, so that Silentwrap can see how to find and uninstall it.

![The page that asks which app an .exe installs](images/guide-own.png)

You can add your own settings, such as a licence key, in step 2. Anyone who can open the package can read them.

## Common questions

**What does it cost?** Nothing. It's open source under the MIT licence, and needs no account or key.

**What does it send out?** Nothing about you or your PCs. It downloads the app list from GitHub and the installers from their vendors.

**How do I patch an app again next month?** Open Silentwrap, and it gets the newest app list by itself. Make a new package and replace the old one in your tool.

**Can I use it from a script?** Yes, with `silentwrap.exe` in `%LOCALAPPDATA%\Programs\Silentwrap`. See [the commands](rust.md#try-it).

**How do I remove it?** Like any app, in Windows Settings. Your packages stay.
