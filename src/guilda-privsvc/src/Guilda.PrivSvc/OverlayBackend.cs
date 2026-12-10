// SPDX-License-Identifier: GPL-3.0-or-later
// The machine overlay on disk. The overlay folder is created by Install-GuildaPrivSvc.ps1 with an admin-only ACL;
// the service writes a package by building it beside the old one and swapping folders, so a failure never leaves
// half a package.

using Guilda.PrivSvc.Core;

namespace Guilda.PrivSvc;

internal sealed class OverlayBackend : IOverlayBackend
{
    private static readonly TimeSpan CheckTimeout = TimeSpan.FromMinutes(3);

    public IReadOnlyList<OverlayFile>? Read(string package)
    {
        var dir = PackageDir(package);
        if (!Directory.Exists(dir))
        {
            return null;
        }
        return ReadFolder(dir);
    }

    public void Write(string package, IReadOnlyList<OverlayFile> files)
    {
        ArgumentNullException.ThrowIfNull(files);
        var target = PackageDir(package);
        var staging = Path.Combine(LocalLayout.OverlayRoot, ".staging", Guid.NewGuid().ToString("N"));
        var trash = Path.Combine(LocalLayout.OverlayRoot, ".trash", Guid.NewGuid().ToString("N"));
        try
        {
            WriteFolder(staging, files);
            if (Directory.Exists(target))
            {
                Directory.CreateDirectory(Path.GetDirectoryName(trash)!);
                Directory.Move(target, trash);
            }
            Directory.Move(staging, target);
        }
        finally
        {
            DeleteQuietly(staging);
            DeleteQuietly(trash);
        }
    }

    public void Remove(string package)
    {
        var target = PackageDir(package);
        if (Directory.Exists(target))
        {
            Directory.Delete(target, recursive: true);
        }
    }

    public IReadOnlyList<string> List()
    {
        Ready();
        return [.. Directory.EnumerateDirectories(LocalLayout.OverlayPackages).Select(Path.GetFileName)
            .Where(LocalRules.IsValidPackage).Select(n => n!).Order(StringComparer.Ordinal)];
    }

    public IReadOnlyList<string> Check(string package, IReadOnlyList<OverlayFile> files)
    {
        if (!File.Exists(LocalLayout.PackageChecker))
        {
            return [$"the package checker is not installed ({LocalLayout.PackageChecker}): run Install-GuildaPrivSvc.ps1 again"];
        }
        if (!File.Exists(LocalLayout.Pwsh))
        {
            return ["PowerShell 7 is not installed for all users"];
        }
        var dir = Path.Combine(LocalLayout.Scratch, Guid.NewGuid().ToString("N"), package);
        try
        {
            WriteFolder(dir, files);
            var result = ProcessRunner.Run(LocalLayout.Pwsh, Commands.PackageChecker(LocalLayout.PackageChecker, dir), CheckTimeout);
            return Commands.ParsePackageChecker(result.Output);
        }
        finally
        {
            DeleteQuietly(Path.GetDirectoryName(dir)!);
        }
    }

    /// <summary>Copies packages out of the overlay for a build (into a folder of the service's).</summary>
    public static void CopyTo(string destination, IEnumerable<string> packages)
    {
        foreach (var p in packages)
        {
            var source = PackageDir(p);
            if (!Directory.Exists(source))
            {
                throw new PrivSvcException(ErrorCode.NotFound, $"{p} is no longer in the overlay");
            }
            WriteFolder(Path.Combine(destination, p), ReadFolder(source));
        }
    }

    private static void Ready()
    {
        if (!Directory.Exists(LocalLayout.OverlayPackages) || LocalLayout.HasReparsePoint(LocalLayout.OverlayPackages))
        {
            throw new PrivSvcException(ErrorCode.Failed,
                $"the overlay folder {LocalLayout.OverlayPackages} is missing or is a link: run Install-GuildaPrivSvc.ps1 again");
        }
    }

    private static string PackageDir(string package)
    {
        Ready();
        return Path.Combine(LocalLayout.OverlayPackages, LocalRules.Package(package));
    }

    private static List<OverlayFile> ReadFolder(string dir)
    {
        var files = new List<OverlayFile>();
        foreach (var path in Directory.EnumerateFiles(dir, "*", SearchOption.AllDirectories))
        {
            if (File.GetAttributes(path).HasFlag(FileAttributes.ReparsePoint))
            {
                throw new PrivSvcException(ErrorCode.Failed, $"{path} is a link; the overlay never holds links");
            }
            var bytes = File.ReadAllBytes(path);
            files.Add(new OverlayFile(Path.GetRelativePath(dir, path).Replace('\\', '/'),
                Convert.ToHexStringLower(System.Security.Cryptography.SHA256.HashData(bytes)), Convert.ToBase64String(bytes)));
        }
        return [.. files.OrderBy(f => f.Path, StringComparer.Ordinal)];
    }

    private static void WriteFolder(string dir, IReadOnlyList<OverlayFile> files)
    {
        Directory.CreateDirectory(dir);
        foreach (var f in files)
        {
            // Paths were checked against the allowlist (LocalRules.CheckFiles): no '..', no rooted paths.
            var path = Path.GetFullPath(Path.Combine(dir, f.Path.Replace('/', Path.DirectorySeparatorChar)));
            if (!path.StartsWith(Path.GetFullPath(dir) + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase))
            {
                throw new PrivSvcException(ErrorCode.InvalidArgument, $"'{f.Path}' leaves the package");
            }
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.WriteAllBytes(path, Convert.FromBase64String(f.Data));
        }
    }

    private static void DeleteQuietly(string dir)
    {
        try
        {
            if (Directory.Exists(dir))
            {
                Directory.Delete(dir, recursive: true);
            }
        }
        catch (IOException)
        {
            // Left for the next run; it is inside the service's own folders.
        }
        catch (UnauthorizedAccessException)
        {
        }
    }
}
