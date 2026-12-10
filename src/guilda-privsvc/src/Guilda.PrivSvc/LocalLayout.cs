// SPDX-License-Identifier: GPL-3.0-or-later
// Where W9 files live. Everything the service runs (the package checker, the builder) comes from its own
// admin-only folder under Program Files, put there by Install-GuildaPrivSvc.ps1, never from a user's folder.

namespace Guilda.PrivSvc;

internal static class LocalLayout
{
    private static string ProgramData => Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData);

    private static string ProgramFiles => Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);

    /// <summary>%ProgramFiles%\GuildaOS: builder\, provisioning\ and tools\common\ (admin-only write).</summary>
    public static string InstallRoot => Path.Combine(ProgramFiles, "GuildaOS");

    public static string PackageChecker => Path.Combine(InstallRoot, "provisioning", "local", "Test-GuildaLocalPackage.ps1");

    public static string Builder => Path.Combine(InstallRoot, "builder", "New-GuildaIso.ps1");

    /// <summary>%ProgramData%\GuildaOS\overlay\packages (SYSTEM and Administrators only).</summary>
    public static string OverlayRoot => Path.Combine(ProgramData, "GuildaOS", "overlay");

    public static string OverlayPackages => Path.Combine(OverlayRoot, "packages");

    /// <summary>The service's own scratch space (inside its SYSTEM-only data folder).</summary>
    public static string Scratch => Path.Combine(ProgramData, "GuildaOS", "privsvc", "scratch");

    public static string BuildsRoot => Path.Combine(ProgramData, "GuildaOS", "builds");

    public static string BuildsWork => Path.Combine(BuildsRoot, "work");

    public static string BuildsOut => Path.Combine(BuildsRoot, "out");

    public static string Pwsh => Path.Combine(ProgramFiles, "PowerShell", "7", "pwsh.exe");

    /// <summary>True when the path, or any folder above it, is a symbolic link or junction.</summary>
    public static bool HasReparsePoint(string path)
    {
        for (var current = new DirectoryInfo(Path.GetFullPath(path)); current is not null; current = current.Parent)
        {
            if (current.Exists && current.Attributes.HasFlag(FileAttributes.ReparsePoint))
            {
                return true;
            }
        }
        return false;
    }
}
