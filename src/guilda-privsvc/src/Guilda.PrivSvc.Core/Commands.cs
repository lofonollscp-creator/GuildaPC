// SPDX-License-Identifier: GPL-3.0-or-later
// Command lines the service runs (winget, sc) and how their output is read. Kept here, away from the
// Windows host, so the exact arguments are unit-tested: they are always passed as an argument list,
// never through a shell, and every value in them has already passed the Rules validators.

using System.Globalization;

namespace Guilda.PrivSvc.Core;

public static class Commands
{
    /// <summary>winget's "no installed package found" result (APPINSTALLER_CLI_ERROR_NO_APPLICATIONS_FOUND).</summary>
    public const int WingetNoApplicationsFound = unchecked((int)0x8A150014);

    private static readonly Dictionary<int, string> WingetErrors = new()
    {
        [unchecked((int)0x8A150014)] = "no installed package matches",
        [unchecked((int)0x8A150010)] = "no package found in the winget source",
        [unchecked((int)0x8A15002B)] = "no applicable update or the package is already installed",
        [unchecked((int)0x8A150011)] = "more than one package matches",
        [unchecked((int)0x8A150101)] = "the installer is in use: close the application and retry",
        [unchecked((int)0x8A150109)] = "a restart is required to finish",
        [unchecked((int)0x8A150036)] = "the installer hash does not match the manifest",
        [unchecked((int)0x8A150049)] = "the package agreements were not accepted",
        [unchecked((int)0x8A15000F)] = "the winget source data is missing or broken",
    };

    /// <summary>Common winget options: only the community source, never a prompt.</summary>
    private static readonly string[] NonInteractive = ["--source", "winget", "--accept-source-agreements", "--disable-interactivity"];

    public static IReadOnlyList<string> WingetList(string packageId) =>
        ["list", "--exact", "--id", Checked(packageId), .. NonInteractive];

    public static IReadOnlyList<string> WingetInstall(string packageId, string? version)
    {
        List<string> args = ["install", "--exact", "--id", Checked(packageId)];
        if (version is not null)
        {
            if (!Rules.IsValidVersion(version))
            {
                throw new PrivSvcException(ErrorCode.InvalidArgument, "version has forbidden characters");
            }
            args.AddRange(["--version", version]);
        }
        args.AddRange(["--scope", "machine", "--silent", "--accept-package-agreements", .. NonInteractive]);
        return args;
    }

    public static IReadOnlyList<string> WingetUninstall(string packageId) =>
        ["uninstall", "--exact", "--id", Checked(packageId), "--silent", "--all-versions", .. NonInteractive];

    /// <summary>
    /// The installed version of <paramref name="packageId"/> from <c>winget list</c> output, or null. The table
    /// headers are localised, so the row is found by its id token and the version is the token after it.
    /// </summary>
    public static string? ParseInstalledVersion(string output, string packageId)
    {
        ArgumentNullException.ThrowIfNull(output);
        foreach (var row in output.Split('\n'))
        {
            var raw = row.TrimEnd('\r');
            // Progress spinners are redrawn with carriage returns: keep what was drawn last.
            var line = raw[(raw.LastIndexOf('\r') + 1)..];
            var tokens = line.Split(' ', StringSplitOptions.RemoveEmptyEntries);
            var at = Array.FindIndex(tokens, t => string.Equals(t, packageId, StringComparison.OrdinalIgnoreCase));
            if (at < 0 || at + 1 >= tokens.Length)
            {
                continue;
            }
            var version = tokens[at + 1];
            // "< 1.2" and "> 1.2" mean winget only knows a bound; keep it visible rather than guessing.
            if (version is "<" or ">" && at + 2 < tokens.Length)
            {
                version = version + " " + tokens[at + 2];
            }
            return version;
        }
        return null;
    }

    public static string DescribeWingetExit(int exitCode) =>
        WingetErrors.TryGetValue(exitCode, out var text)
            ? $"winget: {text} (0x{exitCode:X8})"
            : string.Create(CultureInfo.InvariantCulture, $"winget failed with exit code 0x{exitCode:X8}");

    /// <summary><c>sc.exe config NAME start= VALUE</c>: sc wants "start=" and the value as separate arguments.</summary>
    public static IReadOnlyList<string> ScConfigStart(string serviceName, StartType startType)
    {
        if (!Rules.IsValidServiceName(serviceName))
        {
            throw new PrivSvcException(ErrorCode.InvalidArgument, "name is not a valid service name");
        }
        var value = startType switch
        {
            StartType.Automatic => "auto",
            StartType.AutomaticDelayed => "delayed-auto",
            StartType.Manual => "demand",
            StartType.Disabled => "disabled",
            _ => throw new PrivSvcException(ErrorCode.InvalidArgument, "start_type is not supported"),
        };
        return ["config", serviceName, "start=", value];
    }

    private static string Checked(string packageId) =>
        Rules.IsValidPackageId(packageId)
            ? packageId
            : throw new PrivSvcException(ErrorCode.InvalidArgument, "package_id must be a winget id such as Publisher.Package");
}
