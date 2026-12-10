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

}

public sealed record WingetHelperResult(bool Ok, string? InstalledVersion, string Status, string Detail);
