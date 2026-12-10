// SPDX-License-Identifier: GPL-3.0-or-later
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Guilda.Ui.Client.Tests;

public sealed class ViewModelTests
{
    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    internal static object? Daemon(string method, JsonObject p) => method switch
    {
        "session.open" when p["provider"]?.GetValue<string>() == "missing" =>
            throw new RpcException(RpcErrors.Provider, "missing: no key"),
        "session.open" => new
        {
            session_id = "s1", conversation_id = p["conversation_id"]?.GetValue<string>(), provider = "anthropic",
            model = "m", saved = true, notices = new[] { "openai skipped" },
            messages = p["conversation_id"] is null ? [] : new object[]
            {
                new { role = "user", text = "hi", tools = Array.Empty<object>(),
                      attachments = new[] { new { name = "a.txt", media_type = "text/plain" } } },
                new { role = "assistant", text = "hello", tools = new[] { new { name = "fs_read", is_error = false } } },
            },
        },
        "session.close" => new { },
        "session.send" when p["text"]!.GetValue<string>() == "fail" => throw new RpcException(RpcErrors.Busy, "busy"),
        "session.send" when p["text"]!.GetValue<string>() == "refused" =>
            throw new RpcException(RpcErrors.AttachmentRefused, "C:\\x\\a.bin: only text files"),
        "session.send" => new { turn_id = "t1" },
        "turn.cancel" => throw new RpcException(RpcErrors.NotFound, "no turn"),
        "approval.respond" when p["approved"]!.GetValue<bool>() => new { },
        "approval.respond" => throw new RpcException(RpcErrors.NotFound, "expired"),
        "undo.apply" when p["scope"]!.GetValue<string>() == "system" => throw new RpcException(RpcErrors.PrivSvc, "declined"),
        "undo.apply" => new { id = "u1", summary = "restored notes.txt" },
        _ => new { },
    };

    internal static T N<T>(object value) => JsonSerializer.Deserialize<T>(JsonSerializer.Serialize(value), Protocol.Json)!;

    private static JsonElement Input => JsonDocument.Parse("""{"path":"a.txt"}""").RootElement;

    [Fact]
    public async Task A_turn_with_text_tools_approval_and_cost()
    {
        await using var daemon = new FakeDaemon(Daemon, out var connection);
        var client = new CoreClient(connection);
        var vm = new ChatViewModel(client, a => a());
        client.Start();
        var changed = new List<string?>();
        vm.PropertyChanged += (_, e) => changed.Add(e.PropertyName);
        ApprovalPrompt? asked = null;
        vm.ApprovalRequested += p => asked = p;

        Assert.False(await vm.SendAsync("before opening"));
        Assert.True(await vm.OpenAsync(new SessionOpenParams()));
        Assert.Equal("anthropic · m", vm.Status);
        Assert.IsType<Notice>(Assert.Single(vm.Items));
        Assert.True(await vm.SendAsync("read a.txt"));
        Assert.True(vm.IsBusy);
        Assert.False(await vm.SendAsync("again while busy"));

        vm.Handle(new TurnText("t1", "s1", "Let me "));
        vm.Handle(new TurnText("t1", "s1", "look."));
        vm.Handle(new TurnText("t1", "other", "not mine"));
        vm.Handle(new ToolStarted("t1", "s1", "c1", "fs_read", Input, "allowed"));
        vm.Handle(new ToolFinished("t1", "s1", "c1", false, "contents"));
        vm.Handle(new ToolFinished("t1", "s1", "unknown", false, "ignored"));
        vm.Handle(new ApprovalRequested("a1", "t1", "s1", "system_service", "T2", Input, "plan: stop Spooler", 300));
        Assert.Equal(1, vm.PendingApprovals);
        Assert.NotNull(asked);
        Assert.True(asked.IsSystemChange && asked.IsPending);
        Assert.Contains("\"path\"", asked.Input, StringComparison.Ordinal);
        await vm.RespondAsync(asked, approved: true);
        Assert.Equal("a1", daemon.Requests.Last()["params"]!["approval_id"]!.GetValue<string>());
        vm.Handle(new ApprovalClosed("a1", "approved"));
        vm.Handle(new ApprovalClosed("zz", "approved"));
        await vm.RespondAsync(asked, approved: true); // already answered: nothing sent
        Assert.Equal(0, vm.PendingApprovals);
        vm.Handle(new ProviderSwitched("t1", "s1", "anthropic", "openai", "gpt", "overloaded"));
        vm.Handle(new TurnText("t1", "s1", "Done."));
        vm.Handle(new TurnCompleted("t1", "s1", "end_turn", "", "openai", "gpt", new TokenUsage(10, 5, 2, 1), "~0.01 USD", "c0ffee"));

        Assert.False(vm.IsBusy);
        Assert.Equal("c0ffee", vm.ConversationId);
        Assert.Equal("openai · gpt · 13 in, 5 out · ~0.01 USD", vm.Status);
        var kinds = vm.Items.Select(i => i.GetType().Name).ToList();
        Assert.Equal(["Notice", "UserMessage", "AssistantMessage", "ToolCall", "ApprovalPrompt", "Notice", "AssistantMessage"], kinds);
        Assert.Equal("Let me look.", ((AssistantMessage)vm.Items[2]).Text);
        var tool = (ToolCall)vm.Items[3];
        Assert.True(tool.Finished && !tool.IsError && tool.Result == "contents" && tool.Name == "fs_read");
        Assert.Equal("c1", tool.CallId);
        Assert.Equal("allowed", tool.Decision);
        Assert.Contains(nameof(ChatViewModel.PendingApprovals), changed);
    }

    [Fact]
    public async Task Refusals_limits_failures_and_cancellation_are_shown()
    {
        await using var daemon = new FakeDaemon(Daemon, out var connection);
        var client = new CoreClient(connection);
        var vm = new ChatViewModel(client, a => a());
        client.Start();
        await vm.OpenAsync(new SessionOpenParams(Save: false));
        await vm.SendAsync("x");
        vm.Handle(new TurnCompleted("t1", "s1", "refusal", "", "anthropic", "m", new TokenUsage(1, 1, 0, 0), "", null));
        await vm.SendAsync("x");
        vm.Handle(new TurnCompleted("t1", "s1", "max_tokens", "", "anthropic", "m", new TokenUsage(1, 1, 0, 0), "", null));
        await vm.SendAsync("x");
        await vm.CancelAsync(); // the fake has no such turn: shown as an error
        vm.Handle(new TurnFailed("t1", "s1", "cancelled", "cancelled"));
        await vm.SendAsync("x");
        vm.Handle(new TurnFailed("t1", "s1", "provider", "anthropic: overloaded"));
        await vm.CancelAsync(); // no turn: nothing to do
        Assert.False(await vm.SendAsync("fail"));
        Assert.False(await vm.SendAsync("  "));
        var notices = vm.Items.OfType<Notice>().Select(n => (n.Text, n.IsError)).ToList();
        Assert.Contains(("The model declined: no details", true), notices);
        Assert.Contains(("The answer was cut at the token limit.", false), notices);
        Assert.Contains(("Stopped.", false), notices);
        Assert.Contains(("anthropic: overloaded", true), notices);
        Assert.Contains(("no turn", true), notices);
        Assert.Contains(("busy", true), notices);
    }

    [Fact]
    public async Task Resuming_rejecting_undo_and_errors()
    {
        await using var daemon = new FakeDaemon(Daemon, out var connection);
        var client = new CoreClient(connection);
        var vm = new ChatViewModel(client, a => a());
        client.Start();
        Assert.False(await vm.OpenAsync(new SessionOpenParams(Provider: "missing")));
        Assert.True(await vm.OpenAsync(new SessionOpenParams(ConversationId: "c0ffee")));
        Assert.True(await vm.OpenAsync(new SessionOpenParams(ConversationId: "c0ffee"))); // closes the first
        Assert.Equal("session.close", daemon.Requests[^2]["method"]!.GetValue<string>());
        Assert.Equal(["UserMessage", "ToolCall", "AssistantMessage", "Notice"], vm.Items.Select(i => i.GetType().Name));
        Assert.True(vm.Saved);
        Assert.Equal("c0ffee", vm.ConversationId);

        await vm.SendAsync("change");
        vm.Handle(new ApprovalRequested("a2", "t1", "s1", "fs_write", "T1", default, "T1 change without undo", 300));
        var prompt = vm.Items.OfType<ApprovalPrompt>().Single();
        Assert.Equal("", prompt.Input);
        Assert.False(prompt.IsSystemChange);
        Assert.Equal(300, prompt.TimeoutSeconds);
        Assert.Equal("fs_write", prompt.Tool);
        Assert.Equal("T1 change without undo", prompt.Reason);
        await vm.RespondAsync(prompt, approved: false); // the fake says it expired
        Assert.True(prompt.IsPending);
        vm.Handle(new ApprovalClosed("a2", "expired"));
        Assert.False(prompt.IsPending);

        Assert.True(await vm.UndoAsync(UndoScope.User));
        Assert.False(await vm.UndoAsync(UndoScope.System));
        Assert.Contains(vm.Items.OfType<Notice>(), n => n.Text == "Undone u1: restored notes.txt");
        Assert.Contains(vm.Items.OfType<Notice>(), n => n.Text == "declined" && n.IsError);
        await Assert.ThrowsAsync<ArgumentNullException>(() => vm.OpenAsync(null!));
        await Assert.ThrowsAsync<ArgumentNullException>(() => vm.RespondAsync(null!, true));
        Assert.Throws<ArgumentNullException>(() => new ChatViewModel(null!, a => a()));
    }

    [Fact]
    public async Task Losing_the_daemon_cancels_pending_approvals()
    {
        var daemon = new FakeDaemon(Daemon, out var connection);
        var client = new CoreClient(connection);
        var vm = new ChatViewModel(client, null!); // null dispatch: run inline
        client.Start();
        await vm.OpenAsync(new SessionOpenParams());
        await vm.SendAsync("x");
        vm.Handle(new ApprovalRequested("a3", "t1", "s1", "fs_write", "T1", Input, "r", 300));
        var closed = new TaskCompletionSource();
        connection.Closed += _ => closed.TrySetResult();
        await daemon.DisposeAsync();
        await closed.Task.WaitAsync(TimeSpan.FromSeconds(5), Ct);
        Assert.False(vm.Connected);
        Assert.False(vm.IsBusy);
        Assert.Equal("cancelled", vm.Items.OfType<ApprovalPrompt>().Single().Outcome);
        Assert.Equal("disconnected", vm.Status);
        Assert.False(await vm.SendAsync("after"));
        Assert.False(await vm.UndoAsync(UndoScope.User));
        await vm.RespondAsync(vm.Items.OfType<ApprovalPrompt>().Single(), true);
    }
}

public sealed class HotkeyTests
{
    [Theory]
    [InlineData("Ctrl+Alt+Space", Hotkey.Control | Hotkey.Alt, 0x20u)]
    [InlineData("ctrl+shift+g", Hotkey.Control | Hotkey.Shift, (uint)'G')]
    [InlineData("Alt+F1", Hotkey.Alt, 0x70u)]
    [InlineData("Control+Alt+F24", Hotkey.Control | Hotkey.Alt, 0x87u)]
    [InlineData("Ctrl+Alt+7", Hotkey.Control | Hotkey.Alt, (uint)'7')]
    [InlineData("Ctrl + PageDown", Hotkey.Control, 0x22u)]
    public void Valid_shortcuts(string text, uint modifiers, uint key)
    {
        var hotkey = Hotkey.Parse(text);
        Assert.Equal(modifiers, hotkey.Modifiers);
        Assert.Equal(key, hotkey.VirtualKey);
        Assert.Equal(modifiers | Hotkey.NoRepeat, hotkey.RegisterFlags);
    }

    [Theory]
    [InlineData("Space")]
    [InlineData("Ctrl+")]
    [InlineData("Shift+A")]
    [InlineData("Win+G")]
    [InlineData("Ctrl+Ctrl+A")]
    [InlineData("Hyper+A")]
    [InlineData("Ctrl+F12")]
    [InlineData("Ctrl+F25")]
    [InlineData("Ctrl+Escape")]
    [InlineData("Ctrl+Fx")]
    public void Refused_shortcuts(string text) => Assert.Throws<FormatException>(() => Hotkey.Parse(text));

    [Fact]
    public void Null_is_refused() => Assert.Throws<ArgumentNullException>(() => Hotkey.Parse(null!));
}

public sealed class CoreProcessTests
{
    [Fact]
    public void The_interpreter_is_found_in_order()
    {
        var files = new HashSet<string>(StringComparer.Ordinal);
        var env = new Dictionary<string, string?>
        {
            ["ProgramFiles"] = Path.Join(Path.GetTempPath(), "pf"),
            ["PATH"] = $"relative;{Path.Join(Path.GetTempPath(), "py")}",
        };
        string? Find() => CoreProcess.FindPython(n => env.GetValueOrDefault(n), files.Contains);
        Assert.Null(Find());
        files.Add(Path.Join("relative", "pythonw.exe"));
        Assert.Null(Find()); // relative PATH entries are never used
        files.Add(Path.Join(Path.GetTempPath(), "py", "pythonw.exe"));
        Assert.Equal(Path.Join(Path.GetTempPath(), "py", "pythonw.exe"), Find());
        files.Add(Path.Join(Path.GetTempPath(), "pf", "GuildaOS", "runtime", "Scripts", "pythonw.exe"));
        Assert.Equal(Path.Join(Path.GetTempPath(), "pf", "GuildaOS", "runtime", "Scripts", "pythonw.exe"), Find());
        env[CoreProcess.PythonVariable] = "/chosen/python";
        Assert.Null(Find()); // chosen but missing: no silent fallback
        files.Add("/chosen/python");
        Assert.Equal("/chosen/python", Find());
        env.Clear();
        Assert.Null(Find());
        Assert.Equal("guilda-core-S-1-5-21-1", CoreProcess.PipeName("S-1-5-21-1"));
        Assert.Equal(["-P", "-m", "guilda_core.server", "--pipe"], CoreProcess.Arguments);
        Assert.Throws<ArgumentNullException>(() => CoreProcess.FindPython(null!, files.Contains));
        Assert.Throws<ArgumentNullException>(() => CoreProcess.FindPython(n => null, null!));
    }

    [Fact]
    public void Restarts_slow_down_and_give_up()
    {
        var policy = new RestartPolicy(maxCrashes: 5, window: TimeSpan.FromMinutes(5));
        var now = DateTimeOffset.UnixEpoch;
        var delays = Enumerable.Range(0, 5).Select(i => policy.OnExit(now.AddSeconds(i))).ToList();
        Assert.Equal([1, 2, 5, 10, 30], delays.Select(d => d!.Value.TotalSeconds));
        Assert.Null(policy.OnExit(now.AddSeconds(6)));
        Assert.Equal(TimeSpan.FromSeconds(1), policy.OnExit(now.AddMinutes(30))); // old crashes forgotten
        policy.Reset();
        Assert.Equal(TimeSpan.FromSeconds(1), new RestartPolicy().OnExit(now));
    }

    [Fact]
    public async Task Attachments_are_queued_sent_once_and_kept_when_refused()
    {
        await using var daemon = new FakeDaemon(ViewModelTests.Daemon, out var connection);
        var client = new CoreClient(connection);
        var vm = new ChatViewModel(client, a => a());
        client.Start();
        Assert.True(await vm.OpenAsync(new SessionOpenParams()));

        Assert.Equal(0, vm.AddAttachments([@"C:\x\a.txt"])); // the core did not announce the feature
        Assert.IsType<Notice>(vm.Items[^1]);
        vm.SupportsAttachments = true;
        Assert.Equal(3, vm.AddAttachments([@"C:\x\a.txt", @"c:\X\A.TXT", "relative.txt", "/home/u/b.png",
                                           @"\\server\share\c.md", "C:x"]));
        Assert.Equal([@"C:\x\a.txt", "/home/u/b.png", @"\\server\share\c.md"], vm.PendingAttachments);

        Assert.False(await vm.SendAsync("refused"));
        Assert.Equal(3, vm.PendingAttachments.Count); // kept, so the user can remove the bad one
        Assert.DoesNotContain(vm.Items, i => i is UserMessage);
        Assert.Contains("only text files", Assert.IsType<Notice>(vm.Items[^1]).Text, StringComparison.Ordinal);

        Assert.True(await vm.SendAsync("look"));
        var sent = daemon.Requests.Last()["params"]!["attachments"]!.AsArray();
        Assert.Equal([@"C:\x\a.txt", "/home/u/b.png", @"\\server\share\c.md"],
                     sent.Select(a => a!["path"]!.GetValue<string>()));
        Assert.Empty(vm.PendingAttachments);
        var user = vm.Items.OfType<UserMessage>().Last();
        Assert.Equal(["a.txt", "b.png", "c.md"], user.Attachments);
        Assert.Equal("Attached: a.txt, b.png, c.md", user.AttachmentsText);

        vm.Handle(new TurnCompleted("t1", "s1", "end_turn", "", "anthropic", "m", new TokenUsage(1, 1, 0, 0), "", "c0"));
        Assert.True(await vm.SendAsync("no files"));
        Assert.Null(daemon.Requests.Last()["params"]!["attachments"]);
        Assert.Equal("", vm.Items.OfType<UserMessage>().Last().AttachmentsText);

        vm.Handle(new TurnCompleted("t1", "s1", "end_turn", "", "anthropic", "m", new TokenUsage(1, 1, 0, 0), "", "c0"));
        Assert.Equal(10, vm.AddAttachments(Enumerable.Range(0, 12).Select(i => $"/f{i}")));
        Assert.Contains("At most 10", Assert.IsType<Notice>(vm.Items[^1]).Text, StringComparison.Ordinal);
        Assert.Throws<ArgumentNullException>(() => vm.AddAttachments(null!));
    }

    [Fact]
    public async Task A_stored_conversation_shows_its_attachments()
    {
        await using var daemon = new FakeDaemon(ViewModelTests.Daemon, out var connection);
        var client = new CoreClient(connection);
        var vm = new ChatViewModel(client, a => a());
        client.Start();
        Assert.True(await vm.OpenAsync(new SessionOpenParams(ConversationId: "c0ffee")));
        Assert.Equal(["a.txt"], vm.Items.OfType<UserMessage>().Single().Attachments);
    }

    [Theory]
    [InlineData(@"C:\dir\file.txt", "file.txt")]
    [InlineData("/home/u/file.txt", "file.txt")]
    [InlineData(@"C:\dir\folder\", "folder")]
    [InlineData("plain", "plain")]
    public void File_names_from_either_kind_of_path(string path, string name) =>
        Assert.Equal(name, ChatViewModel.FileName(path));

    private static readonly string[] Features = ["attachments"];

    [Fact]
    public void Initialize_features()
    {
        var info = ViewModelTests.N<InitializeResult>(new
        {
            protocol = 1, core_version = "0.8.0", history = new { enabled = true, encrypted = true },
            providers = Array.Empty<object>(), privileged = false, ui = new { frontend = "winui", hotkey = "Ctrl+Alt+Space" },
            features = Features,
        });
        Assert.True(info.Supports("attachments"));
        Assert.False(info with { Features = null } is { } old && old.Supports("attachments"));
    }
}
