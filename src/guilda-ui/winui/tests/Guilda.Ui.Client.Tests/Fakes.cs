// SPDX-License-Identifier: GPL-3.0-or-later
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Threading.Channels;

namespace Guilda.Ui.Client.Tests;

/// <summary>One end of an in-memory duplex pipe.</summary>
internal sealed class DuplexStream(ChannelReader<byte[]> input, ChannelWriter<byte[]> output) : Stream
{
    private byte[] _pending = [];
    private int _offset;

    public static (DuplexStream Client, DuplexStream Server) Pair()
    {
        var up = Channel.CreateUnbounded<byte[]>();
        var down = Channel.CreateUnbounded<byte[]>();
        return (new DuplexStream(down.Reader, up.Writer), new DuplexStream(up.Reader, down.Writer));
    }

    public override bool CanRead => true;
    public override bool CanWrite => true;
    public override bool CanSeek => false;
    public override long Length => throw new NotSupportedException();
    public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }

    public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default)
    {
        if (_offset >= _pending.Length)
        {
            if (!await input.WaitToReadAsync(cancellationToken).ConfigureAwait(false) || !input.TryRead(out var next))
            {
                return 0;
            }
            _pending = next;
            _offset = 0;
        }
        var count = Math.Min(buffer.Length, _pending.Length - _offset);
        _pending.AsMemory(_offset, count).CopyTo(buffer);
        _offset += count;
        return count;
    }

    public override ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken cancellationToken = default)
    {
        if (!output.TryWrite(buffer.ToArray()))
        {
            throw new IOException("the other end is closed");
        }
        return ValueTask.CompletedTask;
    }

    public override int Read(byte[] buffer, int offset, int count) =>
        ReadAsync(buffer.AsMemory(offset, count)).AsTask().GetAwaiter().GetResult();

    public override void Write(byte[] buffer, int offset, int count) =>
        WriteAsync(buffer.AsMemory(offset, count)).AsTask().GetAwaiter().GetResult();

    public override void Flush() { }
    public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
    public override void SetLength(long value) => throw new NotSupportedException();

    protected override void Dispose(bool disposing)
    {
        output.TryComplete();
        base.Dispose(disposing);
    }
}

/// <summary>A scripted daemon on the server end of a <see cref="DuplexStream"/>: answers each request with
/// the handler's result (or error), and can push notifications.</summary>
internal sealed class FakeDaemon : IAsyncDisposable
{
    private readonly DuplexStream _stream;
    private readonly Task _loop;

    public FakeDaemon(Func<string, JsonObject, object?> handler, out RpcConnection connection)
    {
        var (client, server) = DuplexStream.Pair();
        _stream = server;
        connection = new RpcConnection(client);
        _loop = Task.Run(async () =>
        {
            var reader = new StreamReader(server, Encoding.UTF8);
            while (await reader.ReadLineAsync().ConfigureAwait(false) is { } line)
            {
                var request = JsonNode.Parse(line)!.AsObject();
                Requests.Add(request);
                if (request["id"] is not { } id)
                {
                    continue;
                }
                var method = request["method"]!.GetValue<string>();
                object? answer;
                try
                {
                    answer = new { jsonrpc = "2.0", id = id.GetValue<long>(),
                                   result = handler(method, request["params"]?.AsObject() ?? []) };
                }
                catch (RpcException exc)
                {
                    answer = new { jsonrpc = "2.0", id = id.GetValue<long>(),
                                   error = new { code = exc.Code, message = exc.Message } };
                }
                await SendAsync(answer).ConfigureAwait(false);
            }
        });
    }

    public List<JsonObject> Requests { get; } = [];

    // Like the daemon, nulls are written out (conversation_id: null), not left out.
    private static readonly JsonSerializerOptions Wire = new() { PropertyNamingPolicy = JsonNamingPolicy.SnakeCaseLower };

    public Task SendAsync(object message) =>
        _stream.WriteAsync(JsonSerializer.SerializeToUtf8Bytes(message, Wire).Append((byte)'\n').ToArray()).AsTask();

    public Task NotifyAsync(string method, object parameters) =>
        SendAsync(new { jsonrpc = "2.0", method, @params = parameters });

    public async ValueTask DisposeAsync()
    {
        await _stream.DisposeAsync().ConfigureAwait(false);
        await Task.WhenAny(_loop, Task.Delay(1000)).ConfigureAwait(false);
    }
}
