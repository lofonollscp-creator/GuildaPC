// SPDX-License-Identifier: GPL-3.0-or-later
// The typed operations GuildaPrivSvc performs. Each one is validated from the wire form, reads the state it is
// about to change (Snapshot), describes the change, applies it, checks it and knows its exact inverse.

using System.Globalization;

namespace Guilda.PrivSvc.Core;

/// <summary>The part of the system state an operation touches, kept in the journal for undo.</summary>
public sealed record Snapshot(
    ServiceState? State = null,
    StartType? StartType = null,
    RegValue? Value = null,
    string? FirstMissingKey = null,
    string? InstalledVersion = null,
    bool Exists = true,
    IReadOnlyList<OverlayFile>? Files = null);

public abstract class Op
{
    public const string ServiceStart = "service.start";
    public const string ServiceStop = "service.stop";
    public const string ServiceSetStart = "service.set_start";
    public const string RegistrySet = "registry.set";
    public const string RegistryDeleteValue = "registry.delete_value";
    public const string WingetInstall = "winget.install";
    public const string WingetUninstall = "winget.uninstall";
    public const string OverlayApply = "overlay.apply";
    public const string OverlayRemove = "overlay.remove";
    public const string IsoRebuild = "iso.rebuild";

    public static readonly IReadOnlyList<string> Kinds =
        [ServiceStart, ServiceStop, ServiceSetStart, RegistrySet, RegistryDeleteValue, WingetInstall, WingetUninstall,
         OverlayApply, OverlayRemove, IsoRebuild];

    public abstract string Kind { get; }

    /// <summary>One line, shown in the consent dialog and the journal.</summary>
    public abstract string Summary { get; }

    /// <summary>
    /// Whether a System Restore point is made first. Not for changes that only write GuildaOS's own files
    /// (the overlay, a new ISO): a restore point would not cover them and their undo is exact.
    /// </summary>
    public virtual bool NeedsRestorePoint => true;

    /// <summary>The validated operation in wire form (canonical: what is hashed and journaled).</summary>
    public abstract Operation ToWire();

    public abstract Snapshot Read(Backends b);

    public abstract IReadOnlyList<Change> Diff(Snapshot before);

    public abstract void Apply(Backends b);

    /// <summary>True when the system now shows the intended state.</summary>
    public abstract bool Verify(Backends b);

    /// <summary>The operation that restores <paramref name="before"/>, or null with the reason in <paramref name="why"/>.</summary>
    public abstract Op? Inverse(Snapshot before, out string why);

    /// <summary>Parse and validate a wire operation: every field is checked, and fields of other kinds are refused.</summary>
    public static Op From(Operation? op, Backends b)
    {
        ArgumentNullException.ThrowIfNull(b);
        if (op is null)
        {
            throw new PrivSvcException(ErrorCode.InvalidRequest, "operation is required");
        }
        return op.Kind switch
        {
            ServiceStart or ServiceStop => ServiceRunOp.Create(op, b),
            ServiceSetStart => ServiceStartTypeOp.Create(op, b),
            RegistrySet => RegistrySetOp.Create(op, b),
            RegistryDeleteValue => RegistryDeleteOp.Create(op, b),
            WingetInstall => WingetInstallOp.Create(op),
            WingetUninstall => WingetUninstallOp.Create(op),
            OverlayApply => OverlayApplyOp.Create(op, b),
            OverlayRemove => OverlayRemoveOp.Create(op, b),
            IsoRebuild => IsoRebuildOp.Create(op, b),
            _ => throw new PrivSvcException(ErrorCode.InvalidArgument,
                $"unknown kind '{op.Kind}'; supported: {string.Join(", ", Kinds)}"),
        };
    }

    internal static void OnlyFields(Operation op, params string[] allowed)
    {
        var set = new Dictionary<string, bool>
        {
            ["name"] = op.Name is not null,
            ["start_type"] = op.StartType is not null,
            ["path"] = op.Path is not null,
            ["value_name"] = op.ValueName is not null,
            ["value_type"] = op.ValueType is not null,
            ["data"] = op.Data is not null,
            ["lines"] = op.Lines is not null,
            ["package_id"] = op.PackageId is not null,
            ["version"] = op.Version is not null,
            ["package"] = op.Package is not null,
            ["commit"] = op.Commit is not null,
            ["files"] = op.Files is not null,
            ["source_iso"] = op.SourceIso is not null,
            ["edition"] = op.Edition is not null,
            ["packages"] = op.Packages is not null,
        };
        var extra = set.Where(kv => kv.Value && !allowed.Contains(kv.Key)).Select(kv => kv.Key).ToList();
        if (extra.Count > 0)
        {
            throw new PrivSvcException(ErrorCode.InvalidArgument, $"{op.Kind} does not take {string.Join(", ", extra)}");
        }
    }

    internal static string Name(StartType t) => t switch
    {
        StartType.Automatic => "automatic",
        StartType.AutomaticDelayed => "automatic (delayed start)",
        StartType.Manual => "manual",
        _ => "disabled",
    };
}

// --------------------------------------------------------------------------------------------- services

internal static class ServiceChecks
{
    public static ServiceInfo Existing(string? name, Backends b)
    {
        if (!Rules.IsValidServiceName(name))
        {
            throw new PrivSvcException(ErrorCode.InvalidArgument, "name is not a valid service name");
        }
        var info = b.Services.Find(name!) ?? throw new PrivSvcException(ErrorCode.NotFound, $"there is no service '{name}'");
        if (info.IsDriver)
        {
            throw new PrivSvcException(ErrorCode.Denied, $"'{name}' is a driver: GuildaOS never changes drivers");
        }
        return info;
    }

    public static void NotProtected(string name, string what)
    {
        if (Rules.ProtectedServices.Contains(name))
        {
            throw new PrivSvcException(ErrorCode.Denied, $"'{name}' is protected: GuildaOS may start it but never {what} it");
        }
    }
}

internal sealed class ServiceRunOp : Op
{
    private readonly string _name;
    private readonly string _display;
    private readonly bool _start;

    private ServiceRunOp(string name, string display, bool start)
    {
        _name = name;
        _display = display;
        _start = start;
    }

    public static ServiceRunOp Create(Operation op, Backends b)
    {
        OnlyFields(op, "name");
        var info = ServiceChecks.Existing(op.Name, b);
        var start = op.Kind == ServiceStart;
        if (!start)
        {
            ServiceChecks.NotProtected(info.Name, "stops");
        }
        return new ServiceRunOp(info.Name, info.DisplayName, start);
    }

    public static ServiceRunOp Trusted(string name, string display, bool start) => new(name, display, start);

    public override string Kind => _start ? ServiceStart : ServiceStop;

    public override string Summary => $"{(_start ? "Start" : "Stop")} the service {_display} ({_name})";

    public override Operation ToWire() => new(Kind, Name: _name);

    public override Snapshot Read(Backends b) =>
        b.Services.Find(_name) is { } s ? new Snapshot(State: s.State) : new Snapshot(Exists: false);

    public override IReadOnlyList<Change> Diff(Snapshot before)
    {
        var target = _start ? ServiceState.Running : ServiceState.Stopped;
        return before.State == target ? [] : [new Change($"service {_name}", Describe(before.State), Describe(target))];
    }

    public override void Apply(Backends b)
    {
        if (_start)
        {
            b.Services.StartService(_name);
        }
        else
        {
            b.Services.StopService(_name);
        }
    }

    public override bool Verify(Backends b) =>
        b.Services.Find(_name)?.State == (_start ? ServiceState.Running : ServiceState.Stopped);

    public override Op? Inverse(Snapshot before, out string why)
    {
        if (_start && Rules.ProtectedServices.Contains(_name))
        {
            why = $"'{_name}' is protected: it is never stopped again by GuildaOS";
            return null;
        }
        why = "";
        return Trusted(_name, _display, !_start);
    }

    private static string Describe(ServiceState? s) => s switch
    {
        ServiceState.Running => "running",
        ServiceState.Stopped => "stopped",
        _ => "other",
    };
}

internal sealed class ServiceStartTypeOp : Op
{
    private readonly string _name;
    private readonly string _display;
    private readonly StartType _type;

    private ServiceStartTypeOp(string name, string display, StartType type)
    {
        _name = name;
        _display = display;
        _type = type;
    }

    public static ServiceStartTypeOp Create(Operation op, Backends b)
    {
        OnlyFields(op, "name", "start_type");
        var info = ServiceChecks.Existing(op.Name, b);
        ServiceChecks.NotProtected(info.Name, "reconfigures");
        if (op.StartType is not { } type || !Enum.IsDefined(type))
        {
            throw new PrivSvcException(ErrorCode.InvalidArgument, "start_type is required");
        }
        return new ServiceStartTypeOp(info.Name, info.DisplayName, type);
    }

    public override string Kind => ServiceSetStart;

    public override string Summary => $"Set the service {_display} ({_name}) to start {Name(_type)}";

    public override Operation ToWire() => new(Kind, Name: _name, StartType: _type);

    public override Snapshot Read(Backends b) =>
        b.Services.Find(_name) is { } s ? new Snapshot(StartType: s.StartType) : new Snapshot(Exists: false);

    public override IReadOnlyList<Change> Diff(Snapshot before) =>
        before.StartType == _type ? [] : [new Change($"service {_name} start type", before.StartType is { } t ? Name(t) : "?", Name(_type))];

    public override void Apply(Backends b) => b.Services.SetStartType(_name, _type);

    public override bool Verify(Backends b) => b.Services.Find(_name)?.StartType == _type;

    public override Op? Inverse(Snapshot before, out string why)
    {
        why = "";
        return before.StartType is { } t ? new ServiceStartTypeOp(_name, _display, t) : null;
    }
}

// --------------------------------------------------------------------------------------------- registry

internal static class RegistryChecks
{
    public static void NoLinks(string subKey, Backends b)
    {
        if (b.Registry.IsLinkOnPath(subKey))
        {
            throw new PrivSvcException(ErrorCode.Denied, $@"HKLM\{subKey} goes through a registry link: refused");
        }
    }

    public static string? FirstMissingKey(string subKey, Backends b)
    {
        // Walk down from the allowed root: the first key that does not exist is where undo stops deleting.
        var parts = subKey.Split('\\');
        var root = Rules.RegistryRoot.Split('\\').Length;
        for (var i = root + 1; i <= parts.Length; i++)
        {
            var path = string.Join('\\', parts[..i]);
            if (!b.Registry.KeyExists(path))
            {
                return path;
            }
        }
        return null;
    }

    public static RegValue ParseValue(Operation op)
    {
        var kind = op.ValueType ?? throw new PrivSvcException(ErrorCode.InvalidArgument, "value_type is required");
        switch (kind)
        {
            case RegistryValueKind.String:
            case RegistryValueKind.ExpandString:
                if (op.Lines is not null)
                {
                    throw new PrivSvcException(ErrorCode.InvalidArgument, "lines is only for multi_string");
                }
                var text = op.Data ?? throw new PrivSvcException(ErrorCode.InvalidArgument, "data is required");
                if (text.Length > Rules.MaxStringData || text.Contains('\0', StringComparison.Ordinal))
                {
                    throw new PrivSvcException(ErrorCode.InvalidArgument, "data is too long or contains NUL");
                }
                return new RegValue(kind, Text: text);
            case RegistryValueKind.Dword:
            case RegistryValueKind.Qword:
                if (op.Lines is not null)
                {
                    throw new PrivSvcException(ErrorCode.InvalidArgument, "lines is only for multi_string");
                }
                return new RegValue(kind, Number: ParseNumber(op.Data, kind == RegistryValueKind.Dword ? uint.MaxValue : ulong.MaxValue));
            case RegistryValueKind.MultiString:
                if (op.Data is not null)
                {
                    throw new PrivSvcException(ErrorCode.InvalidArgument, "multi_string takes lines, not data");
                }
                var lines = op.Lines ?? throw new PrivSvcException(ErrorCode.InvalidArgument, "lines is required");
                if (lines.Count > Rules.MaxLines || lines.Any(l => l is null || l.Length > Rules.MaxLineLength || l.Contains('\0', StringComparison.Ordinal)))
                {
                    throw new PrivSvcException(ErrorCode.InvalidArgument, "too many lines, or a line too long or with NUL");
                }
                return new RegValue(kind, Lines: [.. lines]);
            default:
                throw new PrivSvcException(ErrorCode.InvalidArgument, "value_type is not supported");
        }
    }

    private static ulong ParseNumber(string? data, ulong max)
    {
        if (string.IsNullOrEmpty(data) || data.Length > 20)
        {
            throw new PrivSvcException(ErrorCode.InvalidArgument, "data must be a decimal or 0x-hex number");
        }
        var ok = data.StartsWith("0x", StringComparison.OrdinalIgnoreCase)
            ? ulong.TryParse(data.AsSpan(2), NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture, out var n)
            : ulong.TryParse(data, NumberStyles.None, CultureInfo.InvariantCulture, out n);
        if (!ok || n > max)
        {
            throw new PrivSvcException(ErrorCode.InvalidArgument, "data must be a decimal or 0x-hex number in range");
        }
        return n;
    }
}

internal sealed class RegistrySetOp : Op
{
    private readonly string _subKey;
    private readonly string _valueName;
    private readonly RegValue _value;

    private RegistrySetOp(string subKey, string valueName, RegValue value)
    {
        _subKey = subKey;
        _valueName = valueName;
        _value = value;
    }

    public static RegistrySetOp Create(Operation op, Backends b)
    {
        OnlyFields(op, "path", "value_name", "value_type", "data", "lines");
        var subKey = Rules.ParseRegistryPath(op.Path);
        var name = Rules.ParseValueName(op.ValueName);
        var value = RegistryChecks.ParseValue(op);
        RegistryChecks.NoLinks(subKey, b);
        return new RegistrySetOp(subKey, name, value);
    }

    public static RegistrySetOp Trusted(string subKey, string valueName, RegValue value) => new(subKey, valueName, value);

    public override string Kind => RegistrySet;

    public override string Summary => $@"Set HKLM\{_subKey} : {_valueName} = {_value.Display}";

    public override Operation ToWire() => new(Kind, Path: $@"HKLM\{_subKey}", ValueName: _valueName, ValueType: _value.Kind,
        Data: _value.Text ?? _value.Number?.ToString(CultureInfo.InvariantCulture), Lines: _value.Lines);

    public override Snapshot Read(Backends b) =>
        new(Value: b.Registry.ReadValue(_subKey, _valueName), FirstMissingKey: RegistryChecks.FirstMissingKey(_subKey, b));

    public override IReadOnlyList<Change> Diff(Snapshot before) =>
        _value.SameAs(before.Value) ? [] : [new Change($@"HKLM\{_subKey} : {_valueName}", before.Value?.Display ?? "(not set)", _value.Display)];

    public override void Apply(Backends b)
    {
        RegistryChecks.NoLinks(_subKey, b);
        b.Registry.WriteValue(_subKey, _valueName, _value);
    }

    public override bool Verify(Backends b) => _value.SameAs(b.Registry.ReadValue(_subKey, _valueName));

    public override Op? Inverse(Snapshot before, out string why)
    {
        why = "";
        return before.Value is { } previous
            ? Trusted(_subKey, _valueName, previous)
            : RegistryDeleteOp.Trusted(_subKey, _valueName, before.FirstMissingKey);
    }
}

internal sealed class RegistryDeleteOp : Op
{
    private readonly string _subKey;
    private readonly string _valueName;
    private readonly string? _cleanupFrom;

    private RegistryDeleteOp(string subKey, string valueName, string? cleanupFrom)
    {
        _subKey = subKey;
        _valueName = valueName;
        _cleanupFrom = cleanupFrom;
    }

    public static RegistryDeleteOp Create(Operation op, Backends b)
    {
        OnlyFields(op, "path", "value_name");
        var subKey = Rules.ParseRegistryPath(op.Path);
        var name = Rules.ParseValueName(op.ValueName);
        RegistryChecks.NoLinks(subKey, b);
        return new RegistryDeleteOp(subKey, name, null);
    }

    /// <summary>Undo of a set that created keys: also remove, if empty, the keys from <paramref name="cleanupFrom"/> down.</summary>
    public static RegistryDeleteOp Trusted(string subKey, string valueName, string? cleanupFrom) => new(subKey, valueName, cleanupFrom);

    public override string Kind => RegistryDeleteValue;

    public override string Summary => $@"Delete HKLM\{_subKey} : {_valueName}";

    public override Operation ToWire() => new(Kind, Path: $@"HKLM\{_subKey}", ValueName: _valueName);

    public override Snapshot Read(Backends b) => new(Value: b.Registry.ReadValue(_subKey, _valueName));

    public override IReadOnlyList<Change> Diff(Snapshot before) =>
        before.Value is null ? [] : [new Change($@"HKLM\{_subKey} : {_valueName}", before.Value.Display, "(not set)")];

    public override void Apply(Backends b)
    {
        RegistryChecks.NoLinks(_subKey, b);
        b.Registry.DeleteValue(_subKey, _valueName);
        if (_cleanupFrom is null)
        {
            return;
        }
        // Remove the keys the original set created, deepest first, and only while they are empty.
        var path = _subKey;
        while (Rules.IsUnder(path, _cleanupFrom))
        {
            if (!b.Registry.DeleteKeyIfEmpty(path) || path.Length == _cleanupFrom.Length)
            {
                break;
            }
            path = path[..path.LastIndexOf('\\')];
        }
    }

    public override bool Verify(Backends b) => b.Registry.ReadValue(_subKey, _valueName) is null;

    public override Op? Inverse(Snapshot before, out string why)
    {
        why = "";
        return before.Value is { } previous ? RegistrySetOp.Trusted(_subKey, _valueName, previous) : null;
    }
}

// --------------------------------------------------------------------------------------------- winget

internal static class WingetChecks
{
    public static string Id(string? id)
    {
        if (!Rules.IsValidPackageId(id))
        {
            throw new PrivSvcException(ErrorCode.InvalidArgument, "package_id must be a winget id such as Publisher.Package");
        }
        return id!;
    }
}

internal sealed class WingetInstallOp : Op
{
    private readonly string _id;
    private readonly string? _version;

    private WingetInstallOp(string id, string? version)
    {
        _id = id;
        _version = version;
    }

    public static WingetInstallOp Create(Operation op)
    {
        OnlyFields(op, "package_id", "version");
        var id = WingetChecks.Id(op.PackageId);
        if (op.Version is not null && !Rules.IsValidVersion(op.Version))
        {
            throw new PrivSvcException(ErrorCode.InvalidArgument, "version has forbidden characters");
        }
        return new WingetInstallOp(id, op.Version);
    }

    public static WingetInstallOp Trusted(string id, string? version) => new(id, version);

    public override string Kind => WingetInstall;

    public override string Summary => $"Install {_id}{(_version is null ? "" : $" {_version}")} from winget for all users";

    public override Operation ToWire() => new(Kind, PackageId: _id, Version: _version);

    public override Snapshot Read(Backends b) => new(InstalledVersion: b.Winget.GetInstalled(_id)?.Version);

    public override IReadOnlyList<Change> Diff(Snapshot before)
    {
        var installed = before.InstalledVersion;
        if (installed is not null && (_version is null || string.Equals(installed, _version, StringComparison.OrdinalIgnoreCase)))
        {
            return [];
        }
        return [new Change($"package {_id}", installed is null ? "not installed" : $"version {installed}",
            _version is null ? "latest version" : $"version {_version}")];
    }

    public override void Apply(Backends b) => b.Winget.Install(_id, _version);

    public override bool Verify(Backends b) => b.Winget.GetInstalled(_id) is { } p
        && (_version is null || string.Equals(p.Version, _version, StringComparison.OrdinalIgnoreCase));

    public override Op? Inverse(Snapshot before, out string why)
    {
        why = "";
        if (before.InstalledVersion is null)
        {
            if (Rules.ProtectedPackages.Contains(_id))
            {
                why = $"'{_id}' is protected: GuildaOS never uninstalls it";
                return null;
            }
            return WingetUninstallOp.Trusted(_id);
        }
        return Trusted(_id, before.InstalledVersion);
    }
}

internal sealed class WingetUninstallOp : Op
{
    private readonly string _id;

    private WingetUninstallOp(string id) => _id = id;

    public static WingetUninstallOp Create(Operation op)
    {
        OnlyFields(op, "package_id");
        var id = WingetChecks.Id(op.PackageId);
        if (Rules.ProtectedPackages.Contains(id))
        {
            throw new PrivSvcException(ErrorCode.Denied, $"'{id}' is protected: GuildaOS never uninstalls it");
        }
        return new WingetUninstallOp(id);
    }

    public static WingetUninstallOp Trusted(string id) => new(id);

    public override string Kind => WingetUninstall;

    public override string Summary => $"Uninstall {_id}";

    public override Operation ToWire() => new(Kind, PackageId: _id);

    public override Snapshot Read(Backends b) => new(InstalledVersion: b.Winget.GetInstalled(_id)?.Version);

    public override IReadOnlyList<Change> Diff(Snapshot before) =>
        before.InstalledVersion is null ? [] : [new Change($"package {_id}", $"version {before.InstalledVersion}", "not installed")];

    public override void Apply(Backends b) => b.Winget.Uninstall(_id);

    public override bool Verify(Backends b) => b.Winget.GetInstalled(_id) is null;

    public override Op? Inverse(Snapshot before, out string why)
    {
        // Best effort: that version may have left the winget repository by the time it is undone.
        why = "";
        return before.InstalledVersion is { } v ? WingetInstallOp.Trusted(_id, v) : null;
    }
}
