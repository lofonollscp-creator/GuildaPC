// SPDX-License-Identifier: GPL-3.0-or-later
// What an iso.rebuild job does on the machine: copy the source ISO into the service's own work folder (so it
// cannot change after it was checked), copy the chosen packages out of the overlay, run the installed builder,
// and clean up. Cancelling kills the builder and discards any image it left mounted.

using System.Diagnostics;
using System.Text;
using Guilda.PrivSvc.Core;

namespace Guilda.PrivSvc;

internal static class IsoBuildJob
{
    private static readonly TimeSpan BuildTimeout = TimeSpan.FromHours(6);

    public static void Run(BuildRequest request, BuildProgress progress)
    {
        if (!File.Exists(LocalLayout.Builder) || !File.Exists(LocalLayout.Pwsh))
        {
            throw new PrivSvcException(ErrorCode.Failed, "the builder or PowerShell 7 is not installed: run Install-GuildaPrivSvc.ps1 again");
        }
        var work = Path.Combine(LocalLayout.BuildsWork, request.Id);
        var staged = Path.Combine(work, "source.iso");
        var packages = Path.Combine(work, "local");
        Directory.CreateDirectory(work);
        Directory.CreateDirectory(LocalLayout.BuildsOut);
        try
        {
            progress.Stage("copying the source ISO");
            if (LocalLayout.HasReparsePoint(request.SourceIso) || !File.Exists(request.SourceIso))
            {
                throw new PrivSvcException(ErrorCode.NotFound, $"{request.SourceIso} is not a regular file");
            }
            using (var from = new FileStream(request.SourceIso, FileMode.Open, FileAccess.Read, FileShare.Read))
            using (var to = new FileStream(staged, FileMode.CreateNew, FileAccess.Write))
            {
                from.CopyToAsync(to, progress.Token).GetAwaiter().GetResult();
            }

            progress.Stage("copying local packages");
            OverlayBackend.CopyTo(packages, request.Packages);

            progress.Stage("building");
            var before = Directory.GetFiles(LocalLayout.BuildsOut, "*.iso").ToHashSet(StringComparer.OrdinalIgnoreCase);
            var args = Commands.Builder(LocalLayout.Builder, staged, request.Edition, request.Id, LocalLayout.BuildsWork,
                LocalLayout.BuildsOut, request.Packages.Count > 0 ? packages : null);
            var code = RunBuilder(args, Path.Combine(work, "builder.log"), Path.Combine(work, "mount"), progress);
            if (code != 0)
            {
                throw new PrivSvcException(ErrorCode.Failed, $"the builder stopped with exit code {code}: see the log");
            }
            var output = Directory.GetFiles(LocalLayout.BuildsOut, "*.iso").FirstOrDefault(f => !before.Contains(f));
            if (output is not null)
            {
                progress.Output(output);
            }
        }
        finally
        {
            // The copy of the source ISO is several GB: never kept.
            TryDelete(staged);
        }
    }

    private static int RunBuilder(IReadOnlyList<string> args, string logPath, string mountDir, BuildProgress progress)
    {
        var info = new ProcessStartInfo(LocalLayout.Pwsh)
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8,
            WorkingDirectory = Environment.SystemDirectory,
        };
        foreach (var a in args)
        {
            info.ArgumentList.Add(a);
        }
        using var log = new StreamWriter(logPath, append: false, Encoding.UTF8) { AutoFlush = true };
        using var process = Process.Start(info) ?? throw new PrivSvcException(ErrorCode.Failed, "could not start the builder");
        void OnLine(object? _, DataReceivedEventArgs e)
        {
            if (e.Data is null)
            {
                return;
            }
            lock (log)
            {
                log.WriteLine(e.Data);
            }
            progress.Log(e.Data);
            if (e.Data.Contains("[builder]", StringComparison.Ordinal) && e.Data.Contains("stage", StringComparison.OrdinalIgnoreCase))
            {
                progress.Stage(e.Data.Trim());
            }
        }
        process.OutputDataReceived += OnLine;
        process.ErrorDataReceived += OnLine;
        process.BeginOutputReadLine();
        process.BeginErrorReadLine();
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(progress.Token);
        timeout.CancelAfter(BuildTimeout);
        try
        {
            process.WaitForExitAsync(timeout.Token).GetAwaiter().GetResult();
        }
        catch (OperationCanceledException)
        {
            process.Kill(entireProcessTree: true);
            process.WaitForExit();
            DiscardMountedImage(mountDir);
            progress.Token.ThrowIfCancellationRequested();
            throw new PrivSvcException(ErrorCode.Failed, $"the build took longer than {BuildTimeout.TotalHours:0} hours");
        }
        process.WaitForExit();
        return process.ExitCode;
    }

    /// <summary>After a kill: unmount the build's image, discarding its changes.</summary>
    private static void DiscardMountedImage(string mountDir)
    {
        var dism = Path.Combine(Environment.SystemDirectory, "Dism.exe");
        try
        {
            if (Directory.Exists(mountDir))
            {
                ProcessRunner.Run(dism, ["/Unmount-Image", $"/MountDir:{mountDir}", "/Discard"], TimeSpan.FromMinutes(15));
            }
            ProcessRunner.Run(dism, ["/Cleanup-Mountpoints"], TimeSpan.FromMinutes(15));
        }
        catch (TimeoutException)
        {
            // Reported by the next build's own checks (stage 03 refuses a busy mount folder).
        }
    }

    private static void TryDelete(string path)
    {
        try
        {
            File.Delete(path);
        }
        catch (IOException)
        {
        }
        catch (UnauthorizedAccessException)
        {
        }
    }
}
