// SPDX-License-Identifier: GPL-3.0-or-later
using System.Buffers;
using System.Collections.Concurrent;
using System.Globalization;
using System.Text;
using System.Text.Json;

namespace Guilda.Ui.Client;

/// <summary>A JSON-RPC 2.0 error answer from the daemon.</summary>
public sealed class RpcException(int code, string message, JsonElement? errorData = null) : Exception(message)
{
    public int Code { get; } = code;
    public JsonElement? ErrorData { get; } = errorData;
}

public static class RpcErrors
{
    public const int UnknownSession = -32001;
    public const int Busy = -32002;
    public const int Provider = -32003;
    public const int PrivSvc = -32004;
    public const int NotFound = -32005;
    public const int NotInitialized = -32006;
    public const int UnsupportedProtocol = -32007;
    public const int AttachmentRefused = -32008;
}

/// <summary>JSON-RPC 2.0 over a duplex stream, one JSON object per line. Requests may overlap; answers are
/// matched by id. Notifications are raised on the reader task: marshal them to the UI thread yourself.</summary>
public sealed class RpcConnection : IAsyncDisposable
{
    private readonly Stream _stream;
    private readonly ConcurrentDictionary<long, TaskCompletionSource<JsonElement>> _pending = new();
    private readonly SemaphoreSlim _writeLock = new(1, 1);
    private readonly CancellationTokenSource _stop = new();
    private Task? _reader;
    private long _nextId;
    private int _closed;

    public RpcConnection(Stream stream)
    {
        ArgumentNullException.ThrowIfNull(stream);
        _stream = stream;
    }

    /// <summary>(method, params) of every notification.</summary>
    public event Action<string, JsonElement>? NotificationReceived;

    /// <summary>The connection ended; the exception says why (null: the daemon closed it).</summary>
    public event Action<Exception?>? Closed;

    public bool IsClosed => Volatile.Read(ref _closed) != 0;

    /// <summary>Every message as received, before it is dispatched (tests check the order with it).</summary>
    internal event Action<JsonElement>? MessageReceived;

    /// <summary>The id the next request will get.</summary>
    internal long PeekNextId() => Interlocked.Read(ref _nextId) + 1;

    /// <summary>Write a line as is (tests send malformed input with it).</summary>
    internal Task SendRawAsync(byte[] line, CancellationToken cancellationToken = default) =>
        WriteAsync(line, cancellationToken);

    /// <summary>A JSON-RPC notification: no id, so no answer.</summary>
    public Task NotifyAsync(string method, object parameters, CancellationToken cancellationToken = default)
    {
        var body = JsonSerializer.SerializeToUtf8Bytes(
            new Dictionary<string, object> { ["jsonrpc"] = "2.0", ["method"] = method, ["params"] = parameters },
            Protocol.Json);
        return WriteAsync([.. body, (byte)'\n'], cancellationToken);
    }

    public void Start() => _reader ??= Task.Run(ReadLoopAsync);

    public async Task<T> CallAsync<T>(string method, object parameters, CancellationToken cancellationToken = default)
    {
        var result = await CallAsync(method, parameters, cancellationToken).ConfigureAwait(false);
        return result.Deserialize<T>(Protocol.Json) ?? throw new JsonException($"{method}: result is null");
    }

    public async Task<JsonElement> CallAsync(string method, object parameters,
                                             CancellationToken cancellationToken = default)
    {
        if (IsClosed)
        {
            throw new IOException("guilda-core is not connected");
        }
        var id = Interlocked.Increment(ref _nextId);
        var answer = new TaskCompletionSource<JsonElement>(TaskCreationOptions.RunContinuationsAsynchronously);
        _pending[id] = answer;
        using var registration = cancellationToken.Register(() =>
        {
            if (_pending.TryRemove(id, out var pending))
            {
                pending.TrySetCanceled(cancellationToken);
            }
        });
        try
        {
            await WriteAsync(EncodeRequest(id, method, parameters), cancellationToken).ConfigureAwait(false);
        }
        catch
        {
            _pending.TryRemove(id, out _);
            throw;
        }
        return await answer.Task.ConfigureAwait(false);
    }

    internal static byte[] EncodeRequest(long id, string method, object parameters)
    {
        var body = JsonSerializer.SerializeToUtf8Bytes(
            new Dictionary<string, object> { ["jsonrpc"] = "2.0", ["id"] = id, ["method"] = method, ["params"] = parameters },
            Protocol.Json);
        if (body.Length + 1 > Protocol.MaxLineBytes)
        {
            throw new ArgumentException($"request of {body.Length} bytes is over the protocol limit", nameof(parameters));
        }
        var line = new byte[body.Length + 1];
        body.CopyTo(line, 0);
        line[^1] = (byte)'\n';
        return line;
    }

    private async Task WriteAsync(byte[] line, CancellationToken cancellationToken)
    {
        await _writeLock.WaitAsync(cancellationToken).ConfigureAwait(false);
        try
        {
            await _stream.WriteAsync(line, cancellationToken).ConfigureAwait(false);
            await _stream.FlushAsync(cancellationToken).ConfigureAwait(false);
        }
        finally
        {
            _writeLock.Release();
        }
    }

    private async Task ReadLoopAsync()
    {
        Exception? reason = null;
        try
        {
            var reader = new LineReader(_stream, Protocol.MaxLineBytes);
            while (await reader.ReadLineAsync(_stop.Token).ConfigureAwait(false) is { } line)
            {
                Dispatch(line);
            }
        }
        catch (OperationCanceledException) when (_stop.IsCancellationRequested)
        {
            // Disposed by us.
        }
        catch (Exception exc) when (exc is IOException or JsonException or InvalidDataException or ObjectDisposedException)
        {
            reason = exc;
        }
        Close(reason);
    }

    private void Dispatch(ReadOnlyMemory<byte> line)
    {
        using var document = JsonDocument.Parse(line);
        var root = document.RootElement;
        if (root.ValueKind != JsonValueKind.Object)
        {
            throw new InvalidDataException("the daemon sent something that is not a JSON object");
        }
        MessageReceived?.Invoke(root.Clone());
        if (root.TryGetProperty("method", out var method))
        {
            var parameters = root.TryGetProperty("params", out var p) ? p.Clone() : default;
            NotificationReceived?.Invoke(method.GetString() ?? "", parameters);
            return;
        }
        if (!root.TryGetProperty("id", out var idElement) || idElement.ValueKind != JsonValueKind.Number)
        {
            // An error about a line we sent that could not be read: nothing to match it to.
            return;
        }
        if (!_pending.TryRemove(idElement.GetInt64(), out var answer))
        {
            return; // cancelled meanwhile
        }
        if (root.TryGetProperty("error", out var error))
        {
            var code = error.GetProperty("code").GetInt32();
            var message = error.TryGetProperty("message", out var m) ? m.GetString() ?? "" : "";
            JsonElement? data = error.TryGetProperty("data", out var d) ? d.Clone() : null;
            answer.TrySetException(new RpcException(code, message, data));
        }
        else
        {
            answer.TrySetResult(root.GetProperty("result").Clone());
        }
    }

    private void Close(Exception? reason)
    {
        if (Interlocked.Exchange(ref _closed, 1) != 0)
        {
            return;
        }
        var failure = new IOException("guilda-core closed the connection", reason);
        foreach (var id in _pending.Keys)
        {
            if (_pending.TryRemove(id, out var pending))
            {
                pending.TrySetException(failure);
            }
        }
        Closed?.Invoke(reason);
    }

    public async ValueTask DisposeAsync()
    {
        await _stop.CancelAsync().ConfigureAwait(false);
        await _stream.DisposeAsync().ConfigureAwait(false);
        if (_reader is not null)
        {
            await _reader.ConfigureAwait(false);
        }
        Close(null);
        _stop.Dispose();
        _writeLock.Dispose();
    }

    public override string ToString() =>
        string.Create(CultureInfo.InvariantCulture, $"RpcConnection(pending={_pending.Count}, closed={IsClosed})");
}

/// <summary>Reads '\n'-terminated lines from a stream, refusing any longer than the limit.</summary>
internal sealed class LineReader(Stream stream, int limit)
{
    private readonly byte[] _buffer = new byte[64 * 1024];
    private readonly ArrayBufferWriter<byte> _line = new();
    private int _start;
    private int _end;

    public async Task<ReadOnlyMemory<byte>?> ReadLineAsync(CancellationToken cancellationToken)
    {
        _line.ResetWrittenCount();
        while (true)
        {
            var newline = Array.IndexOf(_buffer, (byte)'\n', _start, _end - _start);
            var take = (newline >= 0 ? newline : _end) - _start;
            if (_line.WrittenCount + take > limit)
            {
                throw new InvalidDataException($"a line from the daemon is over {limit} bytes");
            }
            _line.Write(_buffer.AsSpan(_start, take));
            if (newline >= 0)
            {
                _start = newline + 1;
                return _line.WrittenSpan.ToArray();
            }
            _start = 0;
            _end = await stream.ReadAsync(_buffer, cancellationToken).ConfigureAwait(false);
            if (_end == 0)
            {
                if (_line.WrittenCount > 0)
                {
                    throw new InvalidDataException("the daemon closed the connection in the middle of a line");
                }
                return null;
            }
        }
    }

    public override string ToString() => Encoding.UTF8.GetString(_line.WrittenSpan);
}
