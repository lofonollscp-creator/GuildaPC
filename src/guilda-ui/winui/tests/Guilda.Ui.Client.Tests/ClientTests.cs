// SPDX-License-Identifier: GPL-3.0-or-later
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Guilda.Ui.Client.Tests;

public sealed class RpcConnectionTests
{
    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    [Fact]
    public async Task Answers_are_matched_to_their_requests_even_out_of_order()
    {
        var (client, server) = DuplexStream.Pair();
        await using var connection = new RpcConnection(client);
        connection.Start();
        var first = connection.CallAsync("a", new EmptyParams(), Ct);
        var second = connection.CallAsync<TurnCancelResult>("b", new TurnCancelParams("t"), Ct);
        var reader = new StreamReader(server);
        var one = JsonNode.Parse((await reader.ReadLineAsync(Ct))!)!;
        var two = JsonNode.Parse((await reader.ReadLineAsync(Ct))!)!;
        Assert.Equal("t", two["params"]!["turn_id"]!.GetValue<string>());
        await Write(server, new { jsonrpc = "2.0", id = two["id"]!.GetValue<long>(), result = new { cancelled = true } });
        await Write(server, new { jsonrpc = "2.0", id = 999, result = new { } }); // nobody waits for it
        await Write(server, new { jsonrpc = "2.0", id = (long?)null, error = new { code = -32700, message = "x" } });
        await Write(server, new { jsonrpc = "2.0", id = one["id"]!.GetValue<long>(),
                                  error = new { code = -32002, message = "busy", data = new { why = 1 } } });
        Assert.True((await second).Cancelled);
        var error = await Assert.ThrowsAsync<RpcException>(() => first);
        Assert.Equal(RpcErrors.Busy, error.Code);
        Assert.Equal(1, error.ErrorData!.Value.GetProperty("why").GetInt32());
        Assert.Contains("pending=0", connection.ToString(), StringComparison.Ordinal);
    }

    [Fact]
    public async Task Notifications_reach_the_handler_and_a_closed_stream_fails_pending_calls()
    {
        var (client, server) = DuplexStream.Pair();
        var connection = new RpcConnection(client);
        var got = new List<string>();
        var closed = new TaskCompletionSource<Exception?>();
        connection.NotificationReceived += (m, _) => got.Add(m);
        connection.Closed += e => closed.TrySetResult(e);
        connection.Start();
        connection.Start(); // idempotent
        var pending = connection.CallAsync("slow", new EmptyParams(), Ct);
        await Write(server, new { jsonrpc = "2.0", method = "turn.text", @params = new { text = "x" } });
        await Write(server, new { jsonrpc = "2.0", method = "no.params" });
        await server.DisposeAsync();
        await Assert.ThrowsAsync<IOException>(() => pending);
        Assert.Equal(["turn.text", "no.params"], got);
        // Pending calls fail first, then Closed is raised: wait for it rather than race it.
        Assert.Null(await closed.Task.WaitAsync(TimeSpan.FromSeconds(5), Ct));
        Assert.True(connection.IsClosed);
        await Assert.ThrowsAsync<IOException>(() => connection.CallAsync("late", new EmptyParams(), Ct));
        await connection.DisposeAsync();
    }

    [Theory]
    [InlineData("[1]\n")]
    [InlineData("{not json\n")]
    [InlineData("{\"jsonrpc\":\"2.0\"")]
    public async Task Malformed_input_closes_the_connection_with_a_reason(string line)
    {
        var (client, server) = DuplexStream.Pair();
        await using var connection = new RpcConnection(client);
        var closed = new TaskCompletionSource<Exception?>();
        connection.Closed += e => closed.TrySetResult(e);
        connection.Start();
        await server.WriteAsync(Encoding.UTF8.GetBytes(line), Ct);
        if (!line.EndsWith('\n'))
        {
            await server.DisposeAsync(); // ends in the middle of a line
        }
        Assert.NotNull(await closed.Task.WaitAsync(TimeSpan.FromSeconds(5), Ct));
    }

    [Fact]
    public async Task A_line_over_the_limit_is_refused()
    {
        var (client, server) = DuplexStream.Pair();
        await using var connection = new RpcConnection(client);
        var closed = new TaskCompletionSource<Exception?>();
        connection.Closed += e => closed.TrySetResult(e);
        connection.Start();
        var chunk = new byte[256 * 1024];
        Array.Fill(chunk, (byte)'x');
        for (var i = 0; i < 5; i++)
        {
            await server.WriteAsync(chunk, Ct);
        }
        Assert.IsType<InvalidDataException>(await closed.Task.WaitAsync(TimeSpan.FromSeconds(5), Ct));
        Assert.Throws<ArgumentException>(() =>
            RpcConnection.EncodeRequest(1, "m", new SessionSendParams("s", new string('y', Protocol.MaxLineBytes))));
    }

    [Fact]
    public async Task A_cancelled_call_stops_waiting_and_a_failed_write_is_reported()
    {
        var (client, server) = DuplexStream.Pair();
        await using var connection = new RpcConnection(client);
        connection.Start();
        using var cancel = new CancellationTokenSource();
        var call = connection.CallAsync("slow", new EmptyParams(), cancel.Token);
        await cancel.CancelAsync();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => call);

        var (broken, other) = DuplexStream.Pair();
        await other.DisposeAsync();
        await using var dead = new RpcConnection(new WriteFails());
        await Assert.ThrowsAsync<IOException>(() => dead.CallAsync("x", new EmptyParams(), Ct));
        await broken.DisposeAsync();
        await server.DisposeAsync();
    }

    [Fact]
    public async Task Disposing_before_start_and_null_streams()
    {
        Assert.Throws<ArgumentNullException>(() => new RpcConnection(null!));
        var (client, _) = DuplexStream.Pair();
        var connection = new RpcConnection(client);
        await connection.DisposeAsync();
        Assert.True(connection.IsClosed);
    }

    internal static Task Write(Stream stream, object message) =>
        stream.WriteAsync(JsonSerializer.SerializeToUtf8Bytes(message).Append((byte)'\n').ToArray(), Ct).AsTask();

    private sealed class WriteFails : MemoryStream
    {
        public override ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken cancellationToken = default) =>
            throw new IOException("pipe broken");
    }
}

public sealed class NotificationTests
{
    [Fact]
    public void Unknown_methods_are_ignored_and_malformed_known_ones_throw()
    {
        using var doc = JsonDocument.Parse("""{"turn_id":"t"}""");
        Assert.Null(Notifications.Parse("turn.something_new", doc.RootElement));
        Assert.ThrowsAny<JsonException>(() => Notifications.Parse("turn.text", doc.RootElement));
        using var nothing = JsonDocument.Parse("null");
        Assert.ThrowsAny<JsonException>(() => Notifications.Parse("turn.text", nothing.RootElement));
    }

    [Fact]
    public async Task The_typed_client_drops_unknown_and_reports_malformed_notifications()
    {
        await using var daemon = new FakeDaemon((_, _) => new { }, out var connection);
        var client = new CoreClient(connection);
        var received = new List<ICoreNotification>();
        var errors = new List<string>();
        client.NotificationReceived += received.Add;
        client.NotificationError += (m, _) => errors.Add(m);
        client.Start();
        await daemon.NotifyAsync("turn.new_kind", new { });
        await daemon.NotifyAsync("turn.text", new { turn_id = "t" });
        await daemon.NotifyAsync("turn.text", new { turn_id = "t", session_id = "s", text = "hi" });
        await client.ShutdownAsync(TestContext.Current.CancellationToken); // a round trip: everything before it arrived
        Assert.Equal(["turn.text"], errors);
        Assert.Equal(new TurnText("t", "s", "hi"), Assert.Single(received));
    }
}
