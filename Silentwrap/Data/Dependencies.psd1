# Versions of the outside tools that Silentwrap downloads and uses at runtime.
# They are pinned so a package built today is built the same way next month.
# Nothing listed here is bundled with Silentwrap.
@{
    PSAppDeployToolkit = @{
        # LGPL-3.0. Installed from the PowerShell Gallery into the Silentwrap cache.
        Version = '4.1.8'
        Guid    = '8c3c366b-8606-4576-9f2d-4051144f7ca2'
    }
}
