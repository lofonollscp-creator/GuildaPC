// SPDX-License-Identifier: GPL-3.0-or-later
using System.Text.Json;
using Guilda.Ui.Client;

namespace Guilda.Ui.Client.Tests;

internal sealed class FakePerformanceRunner : IPerformanceRunner
{
    public List<string[]> Calls { get; } = [];
    public Dictionary<string, string> Answers { get; } = [];
    public Exception? Fail { get; set; }
    public bool GameActive { get; set; }

    public Task<JsonElement?> RunJsonAsync(IReadOnlyList<string> arguments, CancellationToken cancellationToken = default)
    {
        cancellationToken.ThrowIfCancellationRequested();
        Calls.Add([.. arguments]);
        if (Fail is not null)
        {
            throw Fail;
        }
        var key = string.Join(' ', arguments.Take(2));
        if (key == "gamemode on" || key == "gamemode off")
        {
            GameActive = key == "gamemode on";
            return Task.FromResult<JsonElement?>(null);
        }
        if (key == "gamemode status")
        {
            return Task.FromResult<JsonElement?>(JsonDocument.Parse(GameActive ? """{"Active":true}""" : """{"Active":false}""").RootElement);
        }
        return Task.FromResult<JsonElement?>(Answers.TryGetValue(key, out var json) ? JsonDocument.Parse(json).RootElement : null);
    }
}

public sealed class PerformanceTests
{
    private static FakePerformanceRunner Runner()
    {
        var runner = new FakePerformanceRunner();
        runner.Answers["health"] = """
            [{"Id":"disk:C:","Status":"Warn","Title":"Disk C:","Detail":"5 % free","Command":"start ms-settings:storagepolicies"},
             {"Id":"memory","Status":"Ok","Title":"Memory","Detail":"16 GB"},
             {"Id":"power","Status":"Info","Title":"Power","Detail":null}, 42]
            """;
        runner.Answers["startup list"] = """
            [{"Name":"Spotify","Location":"UserRun","Enabled":true},
             {"Name":"SecurityHealth","Location":"MachineRun","Enabled":true,"Protected":true},
             {"Location":"UserRun"}]
            """;
        return runner;
    }

    [Fact]
    public async Task RefreshReadsHealthStartupAndTheGameSession()
    {
        var runner = Runner();
        var vm = new PerformanceViewModel(runner);
        await vm.RefreshAsync(TestContext.Current.CancellationToken);
        Assert.Equal(3, vm.Health.Count);
        Assert.Equal(1, vm.WarningCount);
        Assert.Equal("!", vm.Health[0].Badge);
        Assert.Equal("✓", vm.Health[1].Badge);
        Assert.Equal("i", vm.Health[2].Badge);
        Assert.Equal("start ms-settings:storagepolicies", vm.Health[0].Command);
        Assert.Equal(2, vm.Startup.Count);
        Assert.False(vm.Startup[1].CanChange);
        Assert.False(vm.GameSessionActive);
        Assert.Equal("1 thing(s) to look at.", vm.Status);
        Assert.True(vm.IsIdle);
    }

    [Fact]
    public async Task ASingleObjectIsAListOfOne()
    {
        var runner = new FakePerformanceRunner();
        runner.Answers["health"] = """{"Status":"Ok","Title":"Memory","Detail":"fine"}""";
        runner.Answers["startup list"] = "\"nothing\"";
        var vm = new PerformanceViewModel(runner);
        await vm.RefreshAsync(TestContext.Current.CancellationToken);
        Assert.Single(vm.Health);
        Assert.Empty(vm.Startup);
        Assert.Equal("Everything looks fine.", vm.Status);
    }

    [Fact]
    public async Task TogglingAStartupAppPassesNameAndLocationAsSeparateArguments()
    {
        var runner = Runner();
        runner.Answers["startup disable"] = """{"Name":"Spotify","Enabled":false,"Changed":true}""";
        var vm = new PerformanceViewModel(runner);
        await vm.RefreshAsync(TestContext.Current.CancellationToken);
        var spotify = vm.Startup[0];
        var changed = new List<string?>();
        spotify.PropertyChanged += (_, e) => changed.Add(e.PropertyName);
        await vm.SetStartupAsync(spotify, false, TestContext.Current.CancellationToken);
        Assert.Equal(["startup", "disable", "-Name", "Spotify", "-Location", "UserRun"], runner.Calls[^1]);
        Assert.False(spotify.Enabled);
        Assert.Contains("Enabled", changed);
        Assert.Contains("guilda startup undo", vm.Status, StringComparison.Ordinal);

        runner.Answers.Remove("startup enable");
        await vm.SetStartupAsync(spotify, true, TestContext.Current.CancellationToken);
        Assert.True(spotify.Enabled);
        Assert.Contains("again", vm.Status, StringComparison.Ordinal);
    }

    [Fact]
    public async Task ProtectedUnchangedAndUnsafeEntriesAreNeverSent()
    {
        var runner = Runner();
        var vm = new PerformanceViewModel(runner);
        await vm.SetStartupAsync(new StartupLine("SecurityHealth", "MachineRun", true, true), false, TestContext.Current.CancellationToken);
        await vm.SetStartupAsync(new StartupLine("Spotify", "UserRun", true, false), true, TestContext.Current.CancellationToken);
        await vm.SetStartupAsync(new StartupLine("-Json", "UserRun", true, false), false, TestContext.Current.CancellationToken);
        await vm.SetStartupAsync(new StartupLine("App", "User\nRun", true, false), false, TestContext.Current.CancellationToken);
        Assert.Empty(runner.Calls);
        Assert.Contains("Settings", vm.Status, StringComparison.Ordinal);
        await Assert.ThrowsAsync<ArgumentNullException>(() => vm.SetStartupAsync(null!, true, TestContext.Current.CancellationToken));
    }

    [Fact]
    public async Task TheGameSessionButtonTurnsItOnAndOff()
    {
        var runner = Runner();
        var vm = new PerformanceViewModel(runner);
        Assert.Equal("Start game session", vm.GameSessionLabel);
        await vm.ToggleGameSessionAsync(TestContext.Current.CancellationToken);
        Assert.True(vm.GameSessionActive);
        Assert.Equal("End game session", vm.GameSessionLabel);
        Assert.Equal(["gamemode", "on"], runner.Calls[0]);
        await vm.ToggleGameSessionAsync(TestContext.Current.CancellationToken);
        Assert.False(vm.GameSessionActive);
        Assert.Equal(["gamemode", "off"], runner.Calls[2]);
        Assert.Contains("back", vm.Status, StringComparison.Ordinal);
    }

    [Theory]
    [InlineData(typeof(InvalidOperationException))]
    [InlineData(typeof(IOException))]
    public async Task ErrorsBecomeAStatusLine(Type error)
    {
        var runner = Runner();
        runner.Fail = (Exception)Activator.CreateInstance(error, "pwsh is missing")!;
        var vm = new PerformanceViewModel(runner);
        await vm.RefreshAsync(TestContext.Current.CancellationToken);
        Assert.Equal("The PC tools could not answer: pwsh is missing", vm.Status);
        Assert.False(vm.IsBusy);
    }

    [Fact]
    public async Task CancellingSaysSo()
    {
        using var cts = new CancellationTokenSource();
        await cts.CancelAsync();
        var vm = new PerformanceViewModel(Runner());
        await vm.RefreshAsync(cts.Token);
        Assert.Equal("Cancelled.", vm.Status);
    }

    [Fact]
    public async Task OneThingAtATime()
    {
        var gate = new TaskCompletionSource();
        var runner = new BlockingRunner(gate.Task);
        var vm = new PerformanceViewModel(runner);
        var first = vm.RefreshAsync(TestContext.Current.CancellationToken);
        Assert.True(vm.IsBusy);
        await vm.ToggleGameSessionAsync(TestContext.Current.CancellationToken);
        Assert.Equal(1, runner.Count);
        gate.SetResult();
        await first;
        Assert.False(vm.IsBusy);
    }

    [Fact]
    public void FindsTheScriptInProgramFilesThenTheLayer()
    {
        var env = new Dictionary<string, string?> { ["ProgramFiles"] = "relative", ["ProgramData"] = Path.GetFullPath("pd") };
        var layer = Path.Join(Path.GetFullPath("pd"), "GuildaOS", "layer", PerformanceScript.Relative);
        Assert.Equal(layer, PerformanceScript.Find(k => env.GetValueOrDefault(k), p => p == layer));
        Assert.Null(PerformanceScript.Find(k => env.GetValueOrDefault(k), _ => false));
        env["ProgramFiles"] = Path.GetFullPath("pf");
        var installed = Path.Join(Path.GetFullPath("pf"), "GuildaOS", PerformanceScript.Relative);
        Assert.Equal(installed, PerformanceScript.Find(k => env.GetValueOrDefault(k), _ => true));
        Assert.Throws<ArgumentNullException>(() => PerformanceScript.Find(null!, _ => true));
        Assert.Throws<ArgumentNullException>(() => PerformanceScript.Find(_ => null, null!));
    }

    [Fact]
    public void ArgumentsEndWithJson()
    {
        Assert.Equal(["-NoLogo", "-NoProfile", "-NonInteractive", "-File", "s.ps1", "health", "-Json"],
                     PerformanceScript.Arguments("s.ps1", ["health"]));
        Assert.False(PerformanceScript.IsSafeValue(""));
        Assert.False(PerformanceScript.IsSafeValue(new string('x', 201)));
        Assert.True(PerformanceScript.IsSafeValue("Spotify"));
    }

    [Fact]
    public void ANullRunnerIsRefused() => Assert.Throws<ArgumentNullException>(() => new PerformanceViewModel(null!));

    private sealed class BlockingRunner(Task gate) : IPerformanceRunner
    {
        public int Count { get; private set; }

        public async Task<JsonElement?> RunJsonAsync(IReadOnlyList<string> arguments, CancellationToken cancellationToken = default)
        {
            Count++;
            await gate.ConfigureAwait(false);
            return null;
        }
    }
}
