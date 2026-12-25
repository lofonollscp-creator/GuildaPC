// SPDX-License-Identifier: GPL-3.0-or-later
using System.Diagnostics;
using System.Text;
using System.Text.Json;
using Guilda.Ui.Client;

namespace Guilda.Ui.Shell;

/// <summary>Starts pwsh with the installed Invoke-GuildaPerformance.ps1 and an argument list (no command line is
/// built, so nothing is re-parsed by a shell), hidden, and reads its JSON (ADR-0023).</summary>
internal sealed class PerformanceRunner(string script) : IPerformanceRunner
{
    private static readonly TimeSpan Timeout = TimeSpan.FromMinutes(3);

    public static PerformanceRunner? FindInstalled()
    {
        var script = PerformanceScript.Find(Environment.GetEnvironmentVariable, File.Exists);
        return script is null ? null : new PerformanceRunner(script);
    }

    public async Task<JsonElement?> RunJsonAsync(IReadOnlyList<string> arguments, CancellationToken cancellationToken = default)
    {
        var start = new ProcessStartInfo("pwsh.exe")
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8,
            WorkingDirectory = Path.GetDirectoryName(script)!,
        };
        foreach (var argument in PerformanceScript.Arguments(script, arguments))
        {
            start.ArgumentList.Add(argument);
        }
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        timeout.CancelAfter(Timeout);
        Process process;
        try
        {
            process = Process.Start(start) ?? throw new InvalidOperationException("pwsh did not start");
        }
        catch (System.ComponentModel.Win32Exception ex)
        {
            throw new InvalidOperationException("PowerShell 7 (pwsh) is not installed", ex);
        }
        using (process)
        {
            var output = process.StandardOutput.ReadToEndAsync(timeout.Token);
            var error = process.StandardError.ReadToEndAsync(timeout.Token);
            try
            {
                await process.WaitForExitAsync(timeout.Token).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                process.Kill(entireProcessTree: true);
                throw;
            }
            var text = (await output.ConfigureAwait(false)).Trim();
            if (process.ExitCode != 0)
            {
                var lines = (await error.ConfigureAwait(false)).Trim().Split('\n');
                throw new InvalidOperationException(lines[^1].Trim() is { Length: > 0 } last ? last[..Math.Min(last.Length, 300)]
                                                                                              : $"exit code {process.ExitCode}");
            }
            if (text.Length == 0)
            {
                return null;
            }
            using var document = JsonDocument.Parse(text);
            return document.RootElement.Clone();
        }
    }
}
