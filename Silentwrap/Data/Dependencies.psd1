# Versions of the outside tools that Silentwrap downloads and uses at runtime.
# They are pinned so a package built today is built the same way next month.
# Nothing listed here is bundled with Silentwrap.
@{
    PSAppDeployToolkit = @{
        # LGPL-3.0. Installed from the PowerShell Gallery into the Silentwrap cache.
        Version = '4.1.8'
        Guid    = '8c3c366b-8606-4576-9f2d-4051144f7ca2'
    }

    IntuneWinAppUtil   = @{
        # Microsoft Win32 Content Prep Tool. Microsoft's own license terms apply.
        # Microsoft keeps the .exe in the repository, not as a release asset, so
        # it is downloaded from the commit the tag points to (a tag can move).
        Version = '1.8.7'
        Tag     = 'v1.8.7'
        Commit  = '1d6cfcbdf8c28edc596337031f74df951f38f718'
        Url     = 'https://raw.githubusercontent.com/microsoft/Microsoft-Win32-Content-Prep-Tool/1d6cfcbdf8c28edc596337031f74df951f38f718/IntuneWinAppUtil.exe'
        Sha256  = 'C1BA45B5CB939E84AF064BB7FF4B38FB3DFE33C8DC1078FD9B157672EAE671F6'
        # The Authenticode signature must be valid and the signer's organisation must be this.
        Signer  = 'Microsoft Corporation'
    }
}
