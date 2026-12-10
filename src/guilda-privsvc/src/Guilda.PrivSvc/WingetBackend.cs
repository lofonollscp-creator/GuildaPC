// SPDX-License-Identifier: GPL-3.0-or-later
// winget as SYSTEM. The winget CLI is not supported in the system context (it is a per-user packaged
// app); the Microsoft.WinGet.Client PowerShell module is, for machine-wide packages. The service runs
// Invoke-GuildaWinget.ps1 from its own admin-only folder with pwsh -File and an argument list.

using Guilda.PrivSvc.Core;

namespace Guilda.PrivSvc;

internal sealed class WingetBackend : IWingetBackend
{
    private static readonly TimeSpan GetTimeout = TimeSpan.FromMinutes(3);
    private static readonly TimeSpan ChangeTimeout = TimeSpan.FromMinutes(30);

    public InstalledPackage? GetInstalled(string packageId)
    {
        var result = Run(Commands.WingetHelper(Script, "Get", packageId, null), GetTimeout);
        return result.InstalledVersion is { } v ? new InstalledPackage(packageId, v) : null;
    }

    public void Install(string packageId, string? version) =>
        Run(Commands.WingetHelper(Script, "Install", packageId, version), ChangeTimeout);

    public void Uninstall(string packageId) =>
        Run(Commands.WingetHelper(Script, "Uninstall", packageId, null), ChangeTimeout);

    private static string Script => Path.Combine(AppContext.BaseDirectory, "Invoke-GuildaWinget.ps1");

    private static WingetHelperResult Run(IReadOnlyList<string> arguments, TimeSpan timeout)
    {
        var pwsh = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "PowerShell", "7", "pwsh.exe");
        if (!File.Exists(pwsh))
        {
            throw new PrivSvcException(ErrorCode.Failed, "PowerShell 7 is not installed for all users");
        }
        var output = ProcessRunner.Run(pwsh, arguments, timeout);
        var result = Commands.ParseWingetHelper(output.Output);
        return result.Ok ? result : throw new PrivSvcException(ErrorCode.Failed, $"winget: {result.Status} ({result.Detail})");
    }
}
