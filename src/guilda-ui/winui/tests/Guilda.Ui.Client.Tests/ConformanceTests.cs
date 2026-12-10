// SPDX-License-Identifier: GPL-3.0-or-later
using System.Diagnostics;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Threading.Channels;

namespace Guilda.Ui.Client.Tests;

/// <summary>Drives the real daemon code (guilda-core/tests/conformance_server.py) through every conformance
/// vector with this client: the requests are the ones the typed records serialise, and every answer and
/// notification must parse into the typed records. Needs Python with guilda-core installed; in CI it must
/// run, elsewhere it is skipped when Python is missing.</summary>
public sealed class ConformanceTests
{
    private static readonly string CoreFolder = FindCoreFolder();

    private static readonly Dictionary<string, (Type Params, Type? Result)> Methods = new()
    {
        ["initialize"] = (typeof(InitializeParams), typeof(InitializeResult)),
        ["session.open"] = (typeof(SessionOpenParams), typeof(SessionOpenResult)),
        ["session.close"] = (typeof(SessionCloseParams), null),
        ["session.send"] = (typeof(SessionSendParams), typeof(SessionSendResult)),
        ["turn.cancel"] = (typeof(TurnCancelParams), typeof(TurnCancelResult)),
        ["approval.respond"] = (typeof(ApprovalRespondParams), null),
        ["history.list"] = (typeof(EmptyParams), typeof(HistoryListResult)),
        ["history.delete"] = (typeof(HistoryDeleteParams), typeof(HistoryDeleteResult)),
        ["undo.list"] = (typeof(UndoListParams), typeof(UndoListResult)),
        ["undo.apply"] = (typeof(UndoApplyParams), typeof(UndoApplyResult)),
        ["shutdown"] = (typeof(EmptyParams), null),
    };

    public static TheoryData<string> Vectors()
    {
        var data = new TheoryData<string>();
        foreach (var file in Directory.GetFiles(Path.Join(AppContext.BaseDirectory, "conformance"), "*.json").Order())
        {
            data.Add(Path.GetFileName(file));
        }
        return data;
    }

    private static string FindCoreFolder()
    {
        for (var dir = new DirectoryInfo(AppContext.BaseDirectory); dir is not null; dir = dir.Parent)
        {
            var candidate = Path.Join(dir.FullName, "src", "guilda-core");
            if (File.Exists(Path.Join(candidate, "tests", "conformance_server.py")))
            {
                return candidate;
            }
        }
        return "";
    }

    private static string? Python()
    {
        var chosen = Environment.GetEnvironmentVariable("GUILDA_TEST_PYTHON");
        if (!string.IsNullOrEmpty(chosen))
        {
            return chosen;
        }
        foreach (var name in OperatingSystem.IsWindows() ? new[] { "python.exe" } : ["python3", "python"])
        {
            foreach (var dir in (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator))
            {
                var path = Path.Join(dir, name);
                if (dir.Length > 0 && File.Exists(path))
                {
                    return path;
                }
            }
        }
        return null;
    }

    [Fact]
    public void Every_vector_is_copied_next_to_the_tests() =>
        Assert.True(Vectors().Count >= 6);

    [Fact]
    public void Every_notification_of_the_schema_has_a_record()
    {
        var schema = JsonNode.Parse(File.ReadAllText(Path.Join(CoreFolder, "protocol", "guilda-core.schema.json")))!;
        var notifications = schema["x-notifications"]!.AsArray().Select(n => n!.GetValue<string>()).ToHashSet();
        var requests = schema["x-requests"]!.AsArray().Select(n => n!.GetValue<string>()).ToHashSet();
        Assert.Equal(notifications, Notifications.Types.Keys.ToHashSet());
        Assert.Equal(requests, Methods.Keys.ToHashSet());
    }

    [Theory]
    [MemberData(nameof(Vectors))]
    public async Task Vector_against_the_real_daemon(string name)
    {
        var python = Python();
        var inCi = Environment.GetEnvironmentVariable("CI") == "true";
        if (python is null || CoreFolder.Length == 0)
        {
            Assert.False(inCi, "CI must run the conformance vectors: Python or src/guilda-core not found");
            Assert.Skip("Python with guilda-core is not available");
        }
        var vector = JsonNode.Parse(File.ReadAllText(Path.Join(AppContext.BaseDirectory, "conformance", name)))!;
        var start = new ProcessStartInfo(python!)
        {
            WorkingDirectory = CoreFolder,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            UseShellExecute = false,
        };
        foreach (var arg in new[] { "-m", "tests.conformance_server", Path.Join("protocol", "conformance", name) })
        {
            start.ArgumentList.Add(arg);
        }
        using var process = Process.Start(start)!;
        try
        {
            await RunAsync(vector, process).WaitAsync(TimeSpan.FromSeconds(30), TestContext.Current.CancellationToken);
        }
        catch (Exception exc) when (exc is not OperationCanceledException)
        {
            var stderr = process.HasExited ? await process.StandardError.ReadToEndAsync(TestContext.Current.CancellationToken) : "";
            throw new InvalidOperationException($"{name}: {exc.Message}\n{stderr}", exc);
        }
        finally
        {
            if (!process.HasExited)
            {
                process.Kill();
            }
        }
    }

    private static async Task RunAsync(JsonNode vector, Process process)
    {
        var stream = new ProcessStream(process);
        await using var connection = new RpcConnection(stream);
        var incoming = Channel.CreateUnbounded<JsonElement>();
        connection.MessageReceived += m => incoming.Writer.TryWrite(m);
        connection.NotificationReceived += (method, parameters) =>
        {
            if (Notifications.Types.ContainsKey(method))
            {
                Assert.NotNull(Notifications.Parse(method, parameters)); // strict: every field the record needs
            }
        };
        connection.Start();
        var saved = new Dictionary<string, JsonNode?>();
        var ids = new Dictionary<long, long>();           // vector id -> id this client used
        var methods = new Dictionary<long, string>();     // id this client used -> method
        var calls = new List<Task>();

        foreach (var step in vector["steps"]!.AsArray())
        {
            if (step!["client"] is { } client)
            {
                var message = Substitute(client, saved)!.AsObject();
                var method = message["method"]!.GetValue<string>();
                var parameters = message["params"] ?? new JsonObject();
                var known = Methods.TryGetValue(method, out var types);
                if (known && step["invalid"] is null)
                {
                    // What this client sends is what its records serialise, and it equals the vector's request.
                    var typed = parameters.Deserialize(types.Params, Protocol.Json)!;
                    var sent = JsonSerializer.SerializeToNode(typed, types.Params, Protocol.Json);
                    Assert.True(JsonNode.DeepEquals(parameters, sent), $"{method}: {sent} != {parameters}");
                    if (message["id"] is { } vectorId)
                    {
                        ids[vectorId.GetValue<long>()] = connection.PeekNextId();
                        methods[connection.PeekNextId()] = method;
                        calls.Add(Observe(connection.CallAsync(method, typed)));
                    }
                    else
                    {
                        await connection.NotifyAsync(method, typed);
                    }
                }
                else if (message["id"] is { } rawId)
                {
                    ids[rawId.GetValue<long>()] = connection.PeekNextId();
                    calls.Add(Observe(connection.CallAsync(method, parameters)));
                }
                else
                {
                    await connection.NotifyAsync(method, parameters);
                }
            }
            else if (step["client_raw"] is { } raw)
            {
                await connection.SendRawAsync(Encoding.UTF8.GetBytes(raw.GetValue<string>() + "\n"));
            }
            else if (step["server"] is { } expected)
            {
                var actual = await incoming.Reader.ReadAsync();
                Match(MapId(expected, ids), JsonNode.Parse(actual.GetRawText()), saved, "$");
                CheckResult(actual, methods);
            }
            else
            {
                var pending = step["server_unordered"]!.AsArray().Select(e => MapId(e!, ids)).ToList();
                for (var count = pending.Count; count > 0; count--)
                {
                    var actual = await incoming.Reader.ReadAsync();
                    var node = JsonNode.Parse(actual.GetRawText());
                    var found = pending.FirstOrDefault(e => Matches(e, node, saved));
                    Assert.True(found is not null, $"unexpected {node}");
                    pending.Remove(found!);
                    CheckResult(actual, methods);
                }
            }
        }
        await Task.WhenAll(calls);
        Assert.False(incoming.Reader.TryRead(out var extra), $"unexpected extra message {extra}");
    }

    private static async Task Observe(Task<JsonElement> call)
    {
        try
        {
            await call.ConfigureAwait(false);
        }
        catch (RpcException)
        {
            // Errors are checked against the vector through the raw message.
        }
    }

    private static void CheckResult(JsonElement message, Dictionary<long, string> methods)
    {
        if (message.TryGetProperty("result", out var result)
            && methods.TryGetValue(message.GetProperty("id").GetInt64(), out var method)
            && Methods[method].Result is { } type)
        {
            Assert.NotNull(result.Deserialize(type, Protocol.Json)); // strict parse of the real answer
        }
    }

    private static JsonNode MapId(JsonNode expected, Dictionary<long, long> ids)
    {
        var copy = expected.DeepClone();
        if (copy is JsonObject obj && obj["id"] is JsonValue id && id.TryGetValue<long>(out var vectorId))
        {
            obj["id"] = ids[vectorId];
        }
        return copy;
    }

    internal static JsonNode? Substitute(JsonNode? node, Dictionary<string, JsonNode?> saved) => node switch
    {
        JsonValue v when v.TryGetValue<string>(out var s) && s.StartsWith("${", StringComparison.Ordinal) =>
            saved[s[2..^1]]?.DeepClone(),
        JsonValue v when v.TryGetValue<string>(out var s) && s.StartsWith("$fixture:", StringComparison.Ordinal) =>
            JsonValue.Create(Path.Combine(AppContext.BaseDirectory, "conformance", "fixtures", s["$fixture:".Length..])),
        JsonObject o => new JsonObject(o.Select(p => KeyValuePair.Create(p.Key, Substitute(p.Value, saved)))),
        JsonArray a => new JsonArray(a.Select(x => Substitute(x, saved)).ToArray()),
        _ => node?.DeepClone(),
    };

    internal static bool Matches(JsonNode expected, JsonNode? actual, Dictionary<string, JsonNode?> saved)
    {
        var trial = new Dictionary<string, JsonNode?>(saved);
        try
        {
            Match(expected, actual, trial, "$");
        }
        catch (Xunit.Sdk.XunitException)
        {
            return false;
        }
        foreach (var (key, value) in trial)
        {
            saved[key] = value;
        }
        return true;
    }

    /// <summary>The vector rules: objects on the expected keys, lists and scalars exactly, "$any",
    /// "$save:name" and "${name}".</summary>
    internal static void Match(JsonNode? expected, JsonNode? actual, Dictionary<string, JsonNode?> saved, string path)
    {
        if (expected is JsonValue value && value.TryGetValue<string>(out var text))
        {
            if (text == "$any")
            {
                return;
            }
            if (text.StartsWith("$save:", StringComparison.Ordinal))
            {
                saved[text[6..]] = actual?.DeepClone();
                return;
            }
            expected = Substitute(expected, saved);
        }
        switch (expected)
        {
            case JsonObject obj:
                var target = Assert.IsType<JsonObject>(actual, exactMatch: false);
                foreach (var (key, item) in obj)
                {
                    Assert.True(target.ContainsKey(key), $"{path}: missing '{key}' in {target}");
                    Match(item, target[key], saved, $"{path}.{key}");
                }
                break;
            case JsonArray list:
                var items = Assert.IsType<JsonArray>(actual, exactMatch: false);
                Assert.True(list.Count == items.Count, $"{path}: {items} != {list}");
                for (var i = 0; i < list.Count; i++)
                {
                    Match(list[i], items[i], saved, $"{path}[{i}]");
                }
                break;
            default:
                Assert.True(JsonNode.DeepEquals(expected, actual), $"{path}: {actual} != {expected}");
                break;
        }
    }
}

/// <summary>A process's stdout (read) and stdin (write) as one stream.</summary>
internal sealed class ProcessStream(Process process) : Stream
{
    private readonly Stream _out = process.StandardOutput.BaseStream;
    private readonly Stream _in = process.StandardInput.BaseStream;

    public override bool CanRead => true;
    public override bool CanWrite => true;
    public override bool CanSeek => false;
    public override long Length => throw new NotSupportedException();
    public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
    public override int Read(byte[] buffer, int offset, int count) => _out.Read(buffer, offset, count);
    public override ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default) =>
        _out.ReadAsync(buffer, cancellationToken);
    public override void Write(byte[] buffer, int offset, int count) => _in.Write(buffer, offset, count);
    public override ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken cancellationToken = default) =>
        _in.WriteAsync(buffer, cancellationToken);
    public override void Flush() => _in.Flush();
    public override Task FlushAsync(CancellationToken cancellationToken) => _in.FlushAsync(cancellationToken);
    public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
    public override void SetLength(long value) => throw new NotSupportedException();

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            _in.Dispose();
        }
        base.Dispose(disposing);
    }
}
