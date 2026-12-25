// SPDX-License-Identifier: GPL-3.0-or-later
using System.Collections.ObjectModel;
using System.Text.Json;

namespace Guilda.Ui.Client;

/// <summary>Runs one command of the installed Invoke-GuildaPerformance.ps1 with <c>-Json</c> and returns its
/// output (ADR-0023). The shell's implementation starts pwsh with an argument list, never a command line.</summary>
public interface IPerformanceRunner
{
    Task<JsonElement?> RunJsonAsync(IReadOnlyList<string> arguments, CancellationToken cancellationToken = default);
}

/// <summary>Where the script is and how pwsh is started: the same paths as guilda_core.performance.</summary>
public static class PerformanceScript
{
    public static readonly string Relative = Path.Join("provisioning", "performance", "Invoke-GuildaPerformance.ps1");

    /// <summary>The installer's copy in %ProgramFiles%\GuildaOS, then the ISO's layer in %ProgramData%. Null when
    /// neither exists: the shell then hides the PC panel.</summary>
    public static string? Find(Func<string, string?> environment, Func<string, bool> fileExists)
    {
        ArgumentNullException.ThrowIfNull(environment);
        ArgumentNullException.ThrowIfNull(fileExists);
        foreach (var (variable, folder) in new[] { ("ProgramFiles", "GuildaOS"), ("ProgramData", Path.Join("GuildaOS", "layer")) })
        {
            var root = environment(variable);
            if (string.IsNullOrEmpty(root) || !Path.IsPathFullyQualified(root))
            {
                continue;
            }
            var candidate = Path.Join(root, folder, Relative);
            if (fileExists(candidate))
            {
                return candidate;
            }
        }
        return null;
    }

    /// <summary>The pwsh arguments for one command; <c>-Json</c> is always last.</summary>
    public static IReadOnlyList<string> Arguments(string script, IEnumerable<string> command) =>
        ["-NoLogo", "-NoProfile", "-NonInteractive", "-File", script, .. command, "-Json"];

    /// <summary>A value the script could read as a parameter name (leading '-') or with control characters is
    /// refused, as in guilda_core.performance.check_value.</summary>
    public static bool IsSafeValue(string value) =>
        value.Length is > 0 and <= 200 && value[0] != '-' && !value.Any(char.IsControl);
}

/// <summary>One line of the health report.</summary>
public sealed record HealthLine(string Status, string Title, string Detail, string? Command)
{
    public bool IsWarning => Status == "Warn";
    public string Badge => Status switch { "Ok" => "✓", "Warn" => "!", _ => "i" };
}

/// <summary>One app that starts with Windows. Toggling asks the script, which journals the change.</summary>
public sealed class StartupLine(string name, string location, bool enabled, bool isProtected) : Observable
{
    private bool _enabled = enabled;

    public string Name { get; } = name;
    public string Location { get; } = location;
    public bool IsProtected { get; } = isProtected;
    public bool CanChange => !IsProtected;

    public bool Enabled
    {
        get => _enabled;
        internal set => Set(ref _enabled, value);
    }
}

/// <summary>The shell's PC panel: the health report, startup apps on/off and the game session button.
/// Every change is one the user can undo with 'guilda startup undo' or 'guilda gamemode off'.</summary>
public sealed class PerformanceViewModel(IPerformanceRunner runner) : Observable
{
    private readonly IPerformanceRunner _runner = runner ?? throw new ArgumentNullException(nameof(runner));
    private bool _busy;
    private bool _gameSessionActive;
    private string _status = "";

    public ObservableCollection<HealthLine> Health { get; } = [];
    public ObservableCollection<StartupLine> Startup { get; } = [];

    public bool IsBusy
    {
        get => _busy;
        private set
        {
            if (Set(ref _busy, value))
            {
                Raise(nameof(IsIdle));
            }
        }
    }

    public bool IsIdle => !_busy;

    public bool GameSessionActive
    {
        get => _gameSessionActive;
        private set
        {
            if (Set(ref _gameSessionActive, value))
            {
                Raise(nameof(GameSessionLabel));
            }
        }
    }

    public string GameSessionLabel => _gameSessionActive ? "End game session" : "Start game session";

    public string Status
    {
        get => _status;
        private set => Set(ref _status, value);
    }

    public int WarningCount => Health.Count(h => h.IsWarning);

    /// <summary>Read everything again: health, startup apps and the game session.</summary>
    public Task RefreshAsync(CancellationToken cancellationToken = default) => Guarded(async () =>
    {
        var health = await _runner.RunJsonAsync(["health"], cancellationToken).ConfigureAwait(true);
        Health.Clear();
        foreach (var item in Items(health))
        {
            Health.Add(new HealthLine(Text(item, "Status") ?? "Info", Text(item, "Title") ?? "", Text(item, "Detail") ?? "",
                                      Text(item, "Command")));
        }
        Raise(nameof(WarningCount));
        var startup = await _runner.RunJsonAsync(["startup", "list"], cancellationToken).ConfigureAwait(true);
        Startup.Clear();
        foreach (var item in Items(startup))
        {
            var name = Text(item, "Name");
            if (name is null)
            {
                continue;
            }
            Startup.Add(new StartupLine(name, Text(item, "Location") ?? "", Flag(item, "Enabled"), Flag(item, "Protected")));
        }
        await ReadGameSessionAsync(cancellationToken).ConfigureAwait(true);
        Status = WarningCount == 0 ? "Everything looks fine." : $"{WarningCount} thing(s) to look at.";
    }, cancellationToken);

    /// <summary>Turn a startup app on or off (Settings > Apps > Startup does the same). Windows Security entries
    /// are never changed: the script refuses them, and the panel does not offer them.</summary>
    public Task SetStartupAsync(StartupLine line, bool enabled, CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(line);
        if (line.IsProtected || line.Enabled == enabled)
        {
            return Task.CompletedTask;
        }
        if (!PerformanceScript.IsSafeValue(line.Name) || !PerformanceScript.IsSafeValue(line.Location))
        {
            Status = "This entry has a name GuildaOS does not pass on; change it in Settings > Apps > Startup.";
            return Task.CompletedTask;
        }
        return Guarded(async () =>
        {
            var result = await _runner.RunJsonAsync(
                ["startup", enabled ? "enable" : "disable", "-Name", line.Name, "-Location", line.Location],
                cancellationToken).ConfigureAwait(true);
            line.Enabled = result is { ValueKind: JsonValueKind.Object } r && r.TryGetProperty("Enabled", out var e)
                ? e.ValueKind == JsonValueKind.True : enabled;
            Status = $"'{line.Name}' {(line.Enabled ? "starts with Windows again" : "no longer starts with Windows")}." +
                     " Undo: guilda startup undo";
        }, cancellationToken);
    }

    /// <summary>Start or end the game session, whichever is not current.</summary>
    public Task ToggleGameSessionAsync(CancellationToken cancellationToken = default) => Guarded(async () =>
    {
        var turningOn = !GameSessionActive;
        await _runner.RunJsonAsync(["gamemode", turningOn ? "on" : "off"], cancellationToken).ConfigureAwait(true);
        await ReadGameSessionAsync(cancellationToken).ConfigureAwait(true);
        Status = GameSessionActive
            ? "Game session on: High performance plan, OneDrive paused. End it here or with 'guilda gamemode off'."
            : "Game session ended: power plan and OneDrive are back.";
    }, cancellationToken);

    private async Task ReadGameSessionAsync(CancellationToken cancellationToken)
    {
        var state = await _runner.RunJsonAsync(["gamemode", "status"], cancellationToken).ConfigureAwait(true);
        GameSessionActive = state is { ValueKind: JsonValueKind.Object } s && Flag(s, "Active");
    }

    private async Task Guarded(Func<Task> work, CancellationToken cancellationToken)
    {
        if (IsBusy)
        {
            return;
        }
        IsBusy = true;
        Status = "Working…";
        try
        {
            await work().ConfigureAwait(true);
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            Status = "Cancelled.";
        }
        catch (Exception ex) when (ex is InvalidOperationException or IOException or JsonException)
        {
            Status = "The PC tools could not answer: " + ex.Message;
        }
        finally
        {
            IsBusy = false;
        }
    }

    /// <summary>ConvertTo-Json gives a single object for a one-item list: accept both.</summary>
    private static JsonElement[] Items(JsonElement? value) => value switch
    {
        { ValueKind: JsonValueKind.Array } a => a.EnumerateArray().Where(e => e.ValueKind == JsonValueKind.Object).ToArray(),
        { ValueKind: JsonValueKind.Object } o => [o],
        _ => [],
    };

    private static string? Text(JsonElement item, string name) =>
        item.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;

    private static bool Flag(JsonElement item, string name) =>
        item.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.True;
}
