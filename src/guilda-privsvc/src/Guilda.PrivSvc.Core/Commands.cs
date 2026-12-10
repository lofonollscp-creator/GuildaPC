// SPDX-License-Identifier: GPL-3.0-or-later
// Command lines the service runs (the winget helper, sc) and how their output is read. Kept here, away from the
// Windows host, so the exact arguments are unit-tested: they are always passed as an argument list,
// never through a shell, and every value in them has already passed the Rules validators.

using System.Text.Json;

namespace Guilda.PrivSvc.Core;

public static class Commands
{
    /// <summary>
    /// <c>pwsh -File Invoke-GuildaWinget.ps1 -Action A -Id ID [-Version V]</c>. The values are validated again
    /// here (and by the script's own parameter patterns), so none can be read as an option.
    /// </summary>
    public static IReadOnlyList<string> WingetHelper(string scriptPath, string action, string packageId, string? version)
    {
        ArgumentNullException.ThrowIfNull(scriptPath);
        if (action is not ("Get" or "Install" or "Uninstall"))
        {
            throw new PrivSvcException(ErrorCode.InvalidArgument, "unknown winget action");
        }
        if (!Rules.IsValidPackageId(packageId))
        {
            throw new PrivSvcException(ErrorCode.InvalidArgument, "package_id must be a winget id such as Publisher.Package");
        }
        List<string> args = ["-NoLogo", "-NoProfile", "-NonInteractive", "-File", scriptPath, "-Action", action, "-Id", packageId];
        if (version is not null)
        {
            if (action != "Install" || !Rules.IsValidVersion(version))
            {
                throw new PrivSvcException(ErrorCode.InvalidArgument, "version is only for install and must be a plain version");
            }
            args.AddRange(["-Version", version]);
        }
        return args;
    }

    /// <summary>The JSON line Invoke-GuildaWinget.ps1 prints last; anything else in the output is ignored.</summary>
    public static WingetHelperResult ParseWingetHelper(string output)
    {
        ArgumentNullException.ThrowIfNull(output);
        var line = output.Split('\n').Select(l => l.Trim()).LastOrDefault(l => l.StartsWith('{'));
        if (line is null)
        {
            throw new PrivSvcException(ErrorCode.Failed, "the winget helper gave no result");
        }
        try
        {
            using var doc = JsonDocument.Parse(line);
            var root = doc.RootElement;
            var installed = root.TryGetProperty("installed_version", out var v) && v.ValueKind == JsonValueKind.String
                && v.GetString() is { Length: > 0 } text ? text : null;
            return new WingetHelperResult(
                root.GetProperty("ok").GetBoolean(),
                installed,
                root.TryGetProperty("status", out var s) ? s.GetString() ?? "" : "",
                root.TryGetProperty("detail", out var d) ? d.GetString() ?? "" : "");
        }
        catch (Exception ex) when (ex is JsonException or KeyNotFoundException or InvalidOperationException)
        {
            throw new PrivSvcException(ErrorCode.Failed, $"the winget helper result is not valid: {ex.Message}");
        }
    }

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


    /// <summary>
    /// <c>pwsh -File Test-GuildaLocalPackage.ps1 -Path DIR -Analyzer IfAvailable -Json</c>: the package checker,
    /// which only parses the package. <paramref name="packageDir"/> is a folder the service itself created.
    /// </summary>
    public static IReadOnlyList<string> PackageChecker(string scriptPath, string packageDir)
    {
        ArgumentNullException.ThrowIfNull(scriptPath);
        ArgumentNullException.ThrowIfNull(packageDir);
        if (!LocalRules.IsValidPackage(Path.GetFileName(packageDir)))
        {
            throw new PrivSvcException(ErrorCode.InvalidArgument, "the package folder must be named after the package");
        }
        return ["-NoLogo", "-NoProfile", "-NonInteractive", "-File", scriptPath, "-Path", packageDir, "-Analyzer", "IfAvailable", "-Json"];
    }

    /// <summary>The problems in the checker's JSON report (its last JSON line); a report that cannot be read is a problem.</summary>
    public static IReadOnlyList<string> ParsePackageChecker(string output)
    {
        ArgumentNullException.ThrowIfNull(output);
        var line = output.Split('\n').Select(l => l.Trim()).LastOrDefault(l => l.StartsWith('{'));
        if (line is null)
        {
            return ["the package checker gave no result"];
        }
        try
        {
            using var doc = JsonDocument.Parse(line);
            var root = doc.RootElement;
            var problems = root.TryGetProperty("Problems", out var p) && p.ValueKind == JsonValueKind.Array
                ? p.EnumerateArray().Select(e => e.ToString()).ToList()
                : [];
            var ok = root.TryGetProperty("Ok", out var o) && o.ValueKind == JsonValueKind.True;
            if (!ok && problems.Count == 0)
            {
                problems.Add("the package checker did not accept the package");
            }
            return ok ? [] : problems;
        }
        catch (JsonException ex)
        {
            return [$"the package checker result is not valid: {ex.Message}"];
        }
    }

    /// <summary>
    /// <c>pwsh -File New-GuildaIso.ps1</c> for iso.rebuild. Never an unattend user (no autounattend.xml) and no
    /// first-logon profile; the ISO is checked against the manifest because no expected hash is passed.
    /// </summary>
    public static IReadOnlyList<string> Builder(string scriptPath, string stagedIso, string edition, string buildId,
        string workRoot, string outputDirectory, string? localPackagesPath)
    {
        ArgumentNullException.ThrowIfNull(scriptPath);
        if (!LocalRules.IsValidEdition(edition))
        {
            throw new PrivSvcException(ErrorCode.InvalidArgument, "edition is not valid");
        }
        if (!System.Text.RegularExpressions.Regex.IsMatch(buildId, "^[A-Za-z0-9-]{1,32}$"))
        {
            throw new PrivSvcException(ErrorCode.InvalidArgument, "build id is not valid");
        }
        List<string> args =
        [
            "-NoLogo", "-NoProfile", "-NonInteractive", "-File", scriptPath,
            "-IsoPath", stagedIso, "-ImageName", edition, "-FirstLogonProfile", "", "-BuildId", buildId,
            "-WorkRoot", workRoot, "-OutputDirectory", outputDirectory,
        ];
        if (localPackagesPath is not null)
        {
            args.AddRange(["-LocalPackagesPath", localPackagesPath]);
        }
        return args;
    }
}

public sealed record WingetHelperResult(bool Ok, string? InstalledVersion, string Status, string Detail);
