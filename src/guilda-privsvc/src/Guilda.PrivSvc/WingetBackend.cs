// SPDX-License-Identifier: GPL-3.0-or-later
// winget run by the service account. SYSTEM has no App Execution Alias for winget, so the executable is
// found in the App Installer package folder.

using Guilda.PrivSvc.Core;

namespace Guilda.PrivSvc;

internal sealed class WingetBackend : IWingetBackend
{
    private static readonly TimeSpan ListTimeout = TimeSpan.FromMinutes(3);
    private static readonly TimeSpan InstallTimeout = TimeSpan.FromMinutes(30);

    public InstalledPackage? GetInstalled(string packageId)
    {
        var result = ProcessRunner.Run(Locate(), Commands.WingetList(packageId), ListTimeout);
        if (result.ExitCode == Commands.WingetNoApplicationsFound)
        {
            return null;
        }
        if (result.ExitCode != 0)
        {
            throw new PrivSvcException(ErrorCode.Failed, Commands.DescribeWingetExit(result.ExitCode));
        }
        var version = Commands.ParseInstalledVersion(result.Output, packageId);
        return version is null ? null : new InstalledPackage(packageId, version);
    }

    public void Install(string packageId, string? version) => Run(Commands.WingetInstall(packageId, version));

    public void Uninstall(string packageId) => Run(Commands.WingetUninstall(packageId));

    private static void Run(IReadOnlyList<string> arguments)
    {
        var result = ProcessRunner.Run(Locate(), arguments, InstallTimeout);
        if (result.ExitCode != 0)
        {
            throw new PrivSvcException(ErrorCode.Failed, Commands.DescribeWingetExit(result.ExitCode));
        }
    }

    /// <summary>The newest Microsoft.DesktopAppInstaller x64 folder under WindowsApps (admin and SYSTEM only).</summary>
    internal static string Locate()
    {
        var apps = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "WindowsApps");
        var best = Directory.Exists(apps)
            ? Directory.EnumerateDirectories(apps, "Microsoft.DesktopAppInstaller_*_x64__8wekyb3d8bbwe")
                .Select(d => (Dir: d, Version: ParseVersion(Path.GetFileName(d))))
                .Where(x => x.Version is not null && File.Exists(Path.Combine(x.Dir, "winget.exe")))
                .OrderByDescending(x => x.Version)
                .FirstOrDefault()
            : default;
        return best.Dir is null
            ? throw new PrivSvcException(ErrorCode.Failed, "winget (App Installer) is not installed for all users")
            : Path.Combine(best.Dir, "winget.exe");
    }

    private static Version? ParseVersion(string folder)
    {
        var parts = folder.Split('_');
        return parts.Length > 1 && Version.TryParse(parts[1], out var v) ? v : null;
    }
}
