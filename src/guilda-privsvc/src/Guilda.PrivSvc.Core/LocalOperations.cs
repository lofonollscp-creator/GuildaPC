// SPDX-License-Identifier: GPL-3.0-or-later
// W9 (ADR-0018): the user's local packages enter the machine overlay only through these typed operations, and
// GuildaOS ISOs are rebuilt only through iso.rebuild: fixed builder, fixed output folder, the source ISO checked
// against the official-hash manifest, packages only from the overlay, and no autounattend.

using System.Security.Cryptography;
using System.Text.RegularExpressions;

namespace Guilda.PrivSvc.Core;

public static partial class LocalRules
{
    public const int MaxFiles = 64;
    public const int MaxFileBytes = 256 * 1024;
    public const int MaxTotalBytes = 512 * 1024;
    public const int MaxBuildPackages = 16;

    public static readonly IReadOnlySet<string> DataExtensions = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
    {
        ".txt", ".md", ".json", ".xml", ".toml", ".yaml", ".yml", ".ini", ".cfg", ".css", ".png", ".jpg", ".jpeg", ".bmp",
        ".ico", ".svg",
    };

    [GeneratedRegex(@"^Guilda\.Local\.[A-Z][A-Za-z0-9]{1,39}$", RegexOptions.CultureInvariant)]
    private static partial Regex PackagePattern();

    [GeneratedRegex(@"^files/[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$", RegexOptions.CultureInvariant)]
    private static partial Regex DataPathPattern();

    [GeneratedRegex(@"^\d{1,4}\.\d{1,4}\.\d{1,6}$", RegexOptions.CultureInvariant)]
    private static partial Regex PackageVersionPattern();

    [GeneratedRegex(@"^[0-9a-f]{40}$", RegexOptions.CultureInvariant)]
    private static partial Regex CommitPattern();

    [GeneratedRegex(@"^[0-9a-f]{64}$", RegexOptions.CultureInvariant)]
    private static partial Regex Sha256Pattern();

    // A local, fixed-drive path such as D:\iso\Win11_26H2_Spanish_x64.iso (no UNC, device or relative paths).
    [GeneratedRegex(@"^[A-Za-z]:\\([A-Za-z0-9 ._()\-]+\\)*[A-Za-z0-9 ._()\-]+\.iso$", RegexOptions.CultureInvariant | RegexOptions.IgnoreCase)]
    private static partial Regex IsoPathPattern();

    [GeneratedRegex(@"^Windows 11 [A-Za-z ]{2,40}$", RegexOptions.CultureInvariant)]
    private static partial Regex EditionPattern();

    public static bool IsValidPackage(string? name) => name is not null && PackagePattern().IsMatch(name);

    public static bool IsValidPackageVersion(string? v) => v is not null && PackageVersionPattern().IsMatch(v);

    public static bool IsValidCommit(string? c) => c is not null && CommitPattern().IsMatch(c);

    public static bool IsValidSha256(string? h) => h is not null && Sha256Pattern().IsMatch(h);

    public static bool IsValidEdition(string? e) => e is not null && EditionPattern().IsMatch(e) && !e.Contains("  ", StringComparison.Ordinal);

    public static bool IsValidIsoPath(string? p) =>
        p is not null && p.Length <= 240 && IsoPathPattern().IsMatch(p)
        && !p.Split('\\').Any(part => part is "." or ".." || part.EndsWith('.') || part.EndsWith(' '));

    /// <summary>The same allowlist as Test-GuildaLocalPackage and guilda-core: what a package may hold.</summary>
    public static bool IsAllowedFile(string package, string? path)
    {
        if (path is null || path.Split('/').Any(p => p is "" or "." or ".."))
        {
            return false;
        }
        if (path == "package.psd1" || path == "README.md" || path == $"{package}.psm1" || path == $"{package}.psd1")
        {
            return true;
        }
        return DataPathPattern().IsMatch(path) && DataExtensions.Contains(Path.GetExtension(path));
    }

    /// <summary>Checks the wire files: allowlist, no duplicates, sizes, and that each SHA-256 matches its content.</summary>
    public static IReadOnlyList<OverlayFile> CheckFiles(string package, IReadOnlyList<OverlayFile>? files)
    {
        if (files is null || files.Count == 0)
        {
            throw new PrivSvcException(ErrorCode.InvalidArgument, "files is required");
        }
        if (files.Count > MaxFiles)
        {
            throw new PrivSvcException(ErrorCode.InvalidArgument, $"a package has at most {MaxFiles} files");
        }
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var total = 0L;
        foreach (var f in files)
        {
            if (f is null || !IsAllowedFile(package, f.Path))
            {
                throw new PrivSvcException(ErrorCode.InvalidArgument, $"'{f?.Path}' is not allowed in a local package");
            }
            if (!seen.Add(f.Path))
            {
                throw new PrivSvcException(ErrorCode.InvalidArgument, $"'{f.Path}' is listed twice");
            }
            if (!IsValidSha256(f.Sha256) || f.Data is null)
            {
                throw new PrivSvcException(ErrorCode.InvalidArgument, $"{f.Path}: sha256 (lowercase hex) and data (base64) are required");
            }
            byte[] bytes;
            try
            {
                bytes = Convert.FromBase64String(f.Data);
            }
            catch (FormatException)
            {
                throw new PrivSvcException(ErrorCode.InvalidArgument, $"{f.Path}: data is not base64");
            }
            if (bytes.Length > MaxFileBytes)
            {
                throw new PrivSvcException(ErrorCode.InvalidArgument, $"{f.Path} is larger than {MaxFileBytes / 1024} KiB");
            }
            total += bytes.Length;
            if (Convert.ToHexStringLower(SHA256.HashData(bytes)) != f.Sha256)
            {
                throw new PrivSvcException(ErrorCode.InvalidArgument, $"{f.Path}: the content does not match its sha256");
            }
        }
        if (total > MaxTotalBytes)
        {
            throw new PrivSvcException(ErrorCode.InvalidArgument, $"a package holds at most {MaxTotalBytes / 1024} KiB");
        }
        if (!seen.Contains("package.psd1"))
        {
            throw new PrivSvcException(ErrorCode.InvalidArgument, "package.psd1 is missing");
        }
        return [.. files.OrderBy(f => f.Path, StringComparer.Ordinal)];
    }

    public static string Package(string? name) => IsValidPackage(name) ? name!
        : throw new PrivSvcException(ErrorCode.InvalidArgument, "package must be a local package name such as Guilda.Local.MyTools");
}

internal static class OverlayDiff
{
    public static IReadOnlyList<Change> Between(string package, IReadOnlyList<OverlayFile> before, IReadOnlyList<OverlayFile> after)
    {
        var old = before.ToDictionary(f => f.Path, f => f.Sha256, StringComparer.Ordinal);
        var now = after.ToDictionary(f => f.Path, f => f.Sha256, StringComparer.Ordinal);
        var changes = new List<Change>();
        foreach (var path in old.Keys.Union(now.Keys).Order(StringComparer.Ordinal))
        {
            var a = old.GetValueOrDefault(path);
            var b = now.GetValueOrDefault(path);
            if (a != b)
            {
                changes.Add(new Change($@"overlay\{package}\{path.Replace('/', '\\')}", Show(a), Show(b)));
            }
        }
        return changes;
    }

    private static string Show(string? sha) => sha is null ? "absent" : $"sha256 {sha[..12]}…";

    public static bool Same(IReadOnlyList<OverlayFile>? a, IReadOnlyList<OverlayFile> b) =>
        a is not null && a.Count == b.Count && Between("x", a, b).Count == 0;
}

internal sealed class OverlayApplyOp : Op
{
    private readonly string _package;
    private readonly string? _version;
    private readonly string? _commit;
    private readonly IReadOnlyList<OverlayFile> _files;

    private OverlayApplyOp(string package, string? version, string? commit, IReadOnlyList<OverlayFile> files)
    {
        _package = package;
        _version = version;
        _commit = commit;
        _files = files;
    }

    public static OverlayApplyOp Create(Operation op, Backends b)
    {
        OnlyFields(op, "package", "version", "commit", "files");
        var package = LocalRules.Package(op.Package);
        if (op.Version is not null && !LocalRules.IsValidPackageVersion(op.Version))
        {
            throw new PrivSvcException(ErrorCode.InvalidArgument, "version must look like 1.0.0");
        }
        if (op.Commit is not null && !LocalRules.IsValidCommit(op.Commit))
        {
            throw new PrivSvcException(ErrorCode.InvalidArgument, "commit must be a full git commit id (40 hex characters)");
        }
        var files = LocalRules.CheckFiles(package, op.Files);
        // The same checks as in the user's repository, run again here: the service never trusts the client's.
        var problems = b.RequireOverlay().Check(package, files);
        if (problems.Count > 0)
        {
            throw new PrivSvcException(ErrorCode.Denied, $"{package} is not valid:\n - {string.Join("\n - ", problems.Take(20))}");
        }
        return new OverlayApplyOp(package, op.Version, op.Commit, files);
    }

    /// <summary>The undo of a change: puts back files the overlay held before, without checking them again.</summary>
    public static OverlayApplyOp Trusted(string package, IReadOnlyList<OverlayFile> files) => new(package, null, null, files);

    public override string Kind => OverlayApply;

    public override bool NeedsRestorePoint => false;

    public override string Summary =>
        $"Put the local package {_package}{(_version is null ? "" : $" {_version}")} in this PC's GuildaOS overlay"
        + $" ({_files.Count} files{(_commit is null ? "" : $", commit {_commit[..12]}")})";

    public override Operation ToWire() => new(Kind, Version: _version, Package: _package, Commit: _commit, Files: _files);

    public override Snapshot Read(Backends b) => new(Files: b.RequireOverlay().Read(_package) ?? []);

    public override IReadOnlyList<Change> Diff(Snapshot before) => OverlayDiff.Between(_package, before.Files ?? [], _files);

    public override void Apply(Backends b) => b.RequireOverlay().Write(_package, _files);

    public override bool Verify(Backends b) => OverlayDiff.Same(b.RequireOverlay().Read(_package), _files);

    public override Op? Inverse(Snapshot before, out string why)
    {
        why = "";
        return before.Files is { Count: > 0 } old ? Trusted(_package, old) : OverlayRemoveOp.Trusted(_package);
    }
}

internal sealed class OverlayRemoveOp : Op
{
    private readonly string _package;

    private OverlayRemoveOp(string package) => _package = package;

    public static OverlayRemoveOp Create(Operation op, Backends b)
    {
        OnlyFields(op, "package");
        _ = b.RequireOverlay();
        return new OverlayRemoveOp(LocalRules.Package(op.Package));
    }

    public static OverlayRemoveOp Trusted(string package) => new(package);

    public override string Kind => OverlayRemove;

    public override bool NeedsRestorePoint => false;

    public override string Summary => $"Remove the local package {_package} from this PC's GuildaOS overlay";

    public override Operation ToWire() => new(Kind, Package: _package);

    public override Snapshot Read(Backends b) => new(Files: b.RequireOverlay().Read(_package) ?? []);

    public override IReadOnlyList<Change> Diff(Snapshot before) => OverlayDiff.Between(_package, before.Files ?? [], []);

    public override void Apply(Backends b) => b.RequireOverlay().Remove(_package);

    public override bool Verify(Backends b) => b.RequireOverlay().Read(_package) is null;

    public override Op? Inverse(Snapshot before, out string why)
    {
        why = "";
        if (before.Files is { Count: > 0 } old)
        {
            return OverlayApplyOp.Trusted(_package, old);
        }
        why = "the package was not in the overlay";
        return null;
    }
}

internal sealed class IsoRebuildOp : Op
{
    public const string OutputFolder = @"%ProgramData%\GuildaOS\builds\out";

    private readonly string _iso;
    private readonly string _edition;
    private readonly IReadOnlyList<string> _packages;

    private IsoRebuildOp(string iso, string edition, IReadOnlyList<string> packages)
    {
        _iso = iso;
        _edition = edition;
        _packages = packages;
    }

    public static IsoRebuildOp Create(Operation op, Backends b)
    {
        OnlyFields(op, "source_iso", "edition", "packages");
        if (b.RequireBuilds().Status().State == BuildState.Running)
        {
            throw new PrivSvcException(ErrorCode.Conflict, "an ISO build is already running: wait for it or cancel it");
        }
        if (!LocalRules.IsValidIsoPath(op.SourceIso))
        {
            throw new PrivSvcException(ErrorCode.InvalidArgument,
                @"source_iso must be a local path to an .iso file, such as D:\iso\Win11_26H2_Spanish_x64.iso");
        }
        if (!LocalRules.IsValidEdition(op.Edition))
        {
            throw new PrivSvcException(ErrorCode.InvalidArgument, "edition must be an image name such as 'Windows 11 Pro'");
        }
        var packages = op.Packages ?? [];
        if (packages.Count > LocalRules.MaxBuildPackages)
        {
            throw new PrivSvcException(ErrorCode.InvalidArgument, $"at most {LocalRules.MaxBuildPackages} packages");
        }
        var inOverlay = b.RequireOverlay().List().ToHashSet(StringComparer.Ordinal);
        var chosen = new List<string>();
        foreach (var p in packages)
        {
            var name = LocalRules.Package(p);
            if (chosen.Contains(name, StringComparer.Ordinal))
            {
                throw new PrivSvcException(ErrorCode.InvalidArgument, $"{name} is listed twice");
            }
            if (!inOverlay.Contains(name))
            {
                throw new PrivSvcException(ErrorCode.NotFound, $"{name} is not in this PC's overlay: apply it first (overlay.apply)");
            }
            chosen.Add(name);
        }
        return new IsoRebuildOp(op.SourceIso!, op.Edition!, chosen);
    }

    public override string Kind => IsoRebuild;

    public override bool NeedsRestorePoint => false;

    public override string Summary =>
        $"Build a GuildaOS ISO from {_iso} ({_edition}) with "
        + (_packages.Count == 0 ? "no local packages" : $"local packages {string.Join(", ", _packages)}");

    public override Operation ToWire() => new(Kind, SourceIso: _iso, Edition: _edition, Packages: _packages);

    /// <summary>The packages' current overlay files, so a plan is bound to exactly what goes into the ISO.</summary>
    public override Snapshot Read(Backends b)
    {
        var overlay = b.RequireOverlay();
        var files = new List<OverlayFile>();
        foreach (var p in _packages)
        {
            files.AddRange((overlay.Read(p) ?? []).Select(f => f with { Path = $"{p}/{f.Path}", Data = "" }));
        }
        return new Snapshot(Files: files);
    }

    public override IReadOnlyList<Change> Diff(Snapshot before)
    {
        List<Change> changes =
        [
            new("source ISO", _iso, "copied, then checked against the official hashes in builder\\manifests\\iso-hashes.json"),
            new("edition", "-", _edition),
            new("new ISO", "-", $"{OutputFolder} (no autounattend: Setup asks everything)"),
        ];
        changes.AddRange(_packages.Select(p => new Change($"local package {p}", "-", "included from the overlay")));
        return changes;
    }

    public override void Apply(Backends b)
    {
        var id = "build-" + Convert.ToHexStringLower(RandomNumberGenerator.GetBytes(4));
        b.RequireBuilds().Start(new BuildRequest(id, _iso, _edition, _packages), Summary);
    }

    public override bool Verify(Backends b) => b.RequireBuilds().Status().State is not BuildState.Idle;

    public override Op? Inverse(Snapshot before, out string why)
    {
        why = $"a build only adds a new ISO under {OutputFolder}; delete it there if you do not want it";
        return null;
    }
}
