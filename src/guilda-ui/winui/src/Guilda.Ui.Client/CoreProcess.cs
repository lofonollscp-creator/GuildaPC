// SPDX-License-Identifier: GPL-3.0-or-later
namespace Guilda.Ui.Client;

/// <summary>How the tray starts the per-user daemon (owner's choice for W6: the tray launches it and keeps
/// it alive). Install-GuildaOS.ps1 puts guilda-core in its own environment under Program Files (W10).</summary>
public static class CoreProcess
{
    public const string PythonVariable = "GUILDA_CORE_PYTHON";
    // -P: the current folder is not put on sys.path, so a file there cannot shadow a module.
    public static readonly IReadOnlyList<string> Arguments = ["-P", "-m", "guilda_core.server", "--pipe"];

    /// <summary>The interpreter, in order: GUILDA_CORE_PYTHON, the runtime Install-GuildaOS.ps1 creates
    /// (%ProgramFiles%\GuildaOS\runtime, a Python environment), then pythonw.exe on the user's PATH. Null
    /// when none exists.</summary>
    public static string? FindPython(Func<string, string?> environment, Func<string, bool> fileExists)
    {
        ArgumentNullException.ThrowIfNull(environment);
        ArgumentNullException.ThrowIfNull(fileExists);
        var chosen = environment(PythonVariable);
        if (!string.IsNullOrWhiteSpace(chosen))
        {
            return fileExists(chosen) ? chosen : null;
        }
        var programFiles = environment("ProgramFiles");
        if (!string.IsNullOrEmpty(programFiles))
        {
            var bundled = Path.Join(programFiles, "GuildaOS", "runtime", "Scripts", "pythonw.exe");
            if (fileExists(bundled))
            {
                return bundled;
            }
        }
        foreach (var folder in (environment("PATH") ?? "").Split(';', StringSplitOptions.RemoveEmptyEntries))
        {
            // Relative PATH entries would resolve against the current folder: never use them.
            if (!Path.IsPathFullyQualified(folder))
            {
                continue;
            }
            var candidate = Path.Join(folder, "pythonw.exe");
            if (fileExists(candidate))
            {
                return candidate;
            }
        }
        return null;
    }

    public static string PipeName(string sid) => "guilda-core-" + sid;
}

/// <summary>When to restart a daemon that exited: quickly at first, then slower, and not at all after
/// too many crashes in a short time (the user gets a message instead of a restart loop).</summary>
public sealed class RestartPolicy(int maxCrashes = 5, TimeSpan? window = null)
{
    private static readonly TimeSpan[] Delays =
        [TimeSpan.FromSeconds(1), TimeSpan.FromSeconds(2), TimeSpan.FromSeconds(5), TimeSpan.FromSeconds(10),
         TimeSpan.FromSeconds(30)];

    private readonly TimeSpan _window = window ?? TimeSpan.FromMinutes(5);
    private readonly Queue<DateTimeOffset> _crashes = new();

    /// <summary>Record an unexpected exit at <paramref name="now"/>; the delay before the next start, or
    /// null to give up.</summary>
    public TimeSpan? OnExit(DateTimeOffset now)
    {
        _crashes.Enqueue(now);
        while (_crashes.Count > 0 && now - _crashes.Peek() > _window)
        {
            _crashes.Dequeue();
        }
        return _crashes.Count > maxCrashes ? null : Delays[Math.Min(_crashes.Count, Delays.Length) - 1];
    }

    public void Reset() => _crashes.Clear();
}
