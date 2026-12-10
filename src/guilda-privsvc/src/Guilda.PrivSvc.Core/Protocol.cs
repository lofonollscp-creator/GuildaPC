// SPDX-License-Identifier: GPL-3.0-or-later
// Wire protocol between guilda-core (user process) and GuildaPrivSvc.
//
// Each message is a 4-byte little-endian length followed by that many bytes of UTF-8 JSON (snake_case).
// Messages above MaxMessageBytes and JSON with unknown members are refused. One request, one response.

using System.Buffers.Binary;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Guilda.PrivSvc.Core;

public static class Protocol
{
    public const int Version = 1;
    // 1 MiB: an overlay.apply request carries a local package inline (at most 512 KiB before base64).
    public const int MaxMessageBytes = 1024 * 1024;
    public const string PipeName = "GuildaPrivSvc";

    public static readonly JsonSerializerOptions Json = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.SnakeCaseLower,
        DictionaryKeyPolicy = JsonNamingPolicy.SnakeCaseLower,
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
        Converters = { new JsonStringEnumConverter(JsonNamingPolicy.SnakeCaseLower, allowIntegerValues: false) },
        MaxDepth = 8,
    };

    public static async Task<byte[]?> ReadFrameAsync(Stream stream, CancellationToken ct)
    {
        ArgumentNullException.ThrowIfNull(stream);
        var header = new byte[4];
        if (!await ReadExactlyOrEndAsync(stream, header, ct).ConfigureAwait(false))
        {
            return null; // the client closed the pipe
        }
        var length = BinaryPrimitives.ReadInt32LittleEndian(header);
        if (length <= 0 || length > MaxMessageBytes)
        {
            throw new PrivSvcException(ErrorCode.InvalidRequest, $"message length {length} is outside 1..{MaxMessageBytes}");
        }
        var body = new byte[length];
        if (!await ReadExactlyOrEndAsync(stream, body, ct).ConfigureAwait(false))
        {
            throw new PrivSvcException(ErrorCode.InvalidRequest, "message ended early");
        }
        return body;
    }

    public static async Task WriteFrameAsync(Stream stream, byte[] body, CancellationToken ct)
    {
        ArgumentNullException.ThrowIfNull(stream);
        ArgumentNullException.ThrowIfNull(body);
        if (body.Length > MaxMessageBytes)
        {
            throw new PrivSvcException(ErrorCode.Failed, "response too large");
        }
        var header = new byte[4];
        BinaryPrimitives.WriteInt32LittleEndian(header, body.Length);
        await stream.WriteAsync(header, ct).ConfigureAwait(false);
        await stream.WriteAsync(body, ct).ConfigureAwait(false);
        await stream.FlushAsync(ct).ConfigureAwait(false);
    }

    public static Request ParseRequest(byte[] body)
    {
        Request? request;
        try
        {
            request = JsonSerializer.Deserialize<Request>(body, Json);
        }
        catch (JsonException ex)
        {
            throw new PrivSvcException(ErrorCode.InvalidRequest, $"invalid JSON: {ex.Message}");
        }
        if (request is null)
        {
            throw new PrivSvcException(ErrorCode.InvalidRequest, "empty request");
        }
        if (request.V != Version)
        {
            throw new PrivSvcException(ErrorCode.InvalidRequest, $"protocol version {request.V} is not supported (expected {Version})");
        }
        return request;
    }

    public static byte[] Serialize<T>(T value) => JsonSerializer.SerializeToUtf8Bytes(value, Json);

    private static async Task<bool> ReadExactlyOrEndAsync(Stream stream, byte[] buffer, CancellationToken ct)
    {
        var read = 0;
        while (read < buffer.Length)
        {
            var n = await stream.ReadAsync(buffer.AsMemory(read), ct).ConfigureAwait(false);
            if (n == 0)
            {
                if (read == 0)
                {
                    return false;
                }
                throw new PrivSvcException(ErrorCode.InvalidRequest, "message ended early");
            }
            read += n;
        }
        return true;
    }
}

public enum RequestAction
{
    Ping,
    Plan,
    Apply,
    Undo,
    Journal,
    BuildStatus,
    BuildCancel,
}

/// <summary>One call. <c>Origin</c> says where the request came from; it is shown in the consent dialog.</summary>
public sealed record Request(
    int V,
    string Id,
    RequestAction Action,
    Operation? Operation = null,
    string? PlanHash = null,
    string? EntryId = null,
    string? Origin = null);

/// <summary>
/// A typed operation. Only the fields of its kind may be set; the validator refuses the rest.
/// Kinds: service.start, service.stop, service.set_start, registry.set, registry.delete_value,
/// winget.install, winget.uninstall, overlay.apply, overlay.remove, iso.rebuild.
/// </summary>
public sealed record Operation(
    string Kind,
    string? Name = null,
    StartType? StartType = null,
    string? Path = null,
    string? ValueName = null,
    RegistryValueKind? ValueType = null,
    string? Data = null,
    IReadOnlyList<string>? Lines = null,
    string? PackageId = null,
    string? Version = null,
    string? Package = null,
    string? Commit = null,
    IReadOnlyList<OverlayFile>? Files = null,
    string? SourceIso = null,
    string? Edition = null,
    IReadOnlyList<string>? Packages = null);

/// <summary>One file of a local package: its path inside the package, SHA-256 (hex) and content (base64).</summary>
public sealed record OverlayFile(string Path, string Sha256, string Data);

public enum StartType
{
    Automatic,
    AutomaticDelayed,
    Manual,
    Disabled,
}

[System.Diagnostics.CodeAnalysis.SuppressMessage("Naming", "CA1720", Justification = "Wire names of registry types.")]
public enum RegistryValueKind
{
    String,
    ExpandString,
    Dword,
    Qword,
    MultiString,
}

public sealed record Change(string Target, string Before, string After);

/// <summary>What an operation would do, computed from the current state. <c>Hash</c> binds an apply to it.</summary>
public sealed record Plan(
    string Summary,
    IReadOnlyList<Change> Changes,
    bool NoChange,
    string Undo,
    string RestorePoint,
    string Hash);

public sealed record JournalSummary(
    string Id,
    DateTimeOffset At,
    string User,
    string Summary,
    string Status);

public sealed record Response(
    int V,
    string Id,
    bool Ok,
    ErrorCode? Error = null,
    string? Message = null,
    Plan? Plan = null,
    string? EntryId = null,
    IReadOnlyList<JournalSummary>? Entries = null,
    string? ServiceVersion = null,
    BuildStatus? Build = null);

public enum BuildState
{
    Idle,
    Running,
    Succeeded,
    Failed,
    Cancelled,
}

/// <summary>The ISO build job (one at a time): its state, the stage it is in and the last lines of its log.</summary>
public sealed record BuildStatus(
    BuildState State,
    string? Id = null,
    string? Summary = null,
    string? Stage = null,
    string? Message = null,
    DateTimeOffset? StartedAt = null,
    DateTimeOffset? FinishedAt = null,
    string? OutputIso = null,
    IReadOnlyList<string>? Log = null);

public enum ErrorCode
{
    InvalidRequest,
    InvalidArgument,
    Unauthorized,
    Denied,
    NotFound,
    Conflict,
    Declined,
    Failed,
}

public sealed class PrivSvcException : Exception
{
    public PrivSvcException(ErrorCode code, string message) : base(message) => Code = code;

    public PrivSvcException() : this(ErrorCode.Failed, "failed") { }

    public PrivSvcException(string message) : this(ErrorCode.Failed, message) { }

    public PrivSvcException(string message, Exception inner) : base(message, inner) => Code = ErrorCode.Failed;

    public ErrorCode Code { get; }
}
