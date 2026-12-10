// SPDX-License-Identifier: GPL-3.0-or-later
// Request parameters, results and notifications of the guilda-core UI protocol, version 1.
// The schema is src/guilda-core/protocol/guilda-core.schema.json; names map to snake_case on the wire.
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Guilda.Ui.Client;

public static class Protocol
{
    public const int Version = 1;
    public const int MaxLineBytes = 1024 * 1024;

    /// <summary>snake_case, nulls left out, and strict: a missing required value or a null where the
    /// type says none fails, so a server that drifts from the schema is noticed at once.</summary>
    public static JsonSerializerOptions Json { get; } = new(JsonSerializerDefaults.Web)
    {
        PropertyNamingPolicy = JsonNamingPolicy.SnakeCaseLower,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
        RespectRequiredConstructorParameters = true,
        RespectNullableAnnotations = true,
    };
}

// ------------------------------------------------------------------ requests

public sealed record ClientInfo(string Name, string Version);
public sealed record InitializeParams(int Protocol, ClientInfo? Client = null);
public sealed record SessionOpenParams(string? Provider = null, string? Model = null, string? ConversationId = null,
                                       bool? Save = null);
public sealed record SessionCloseParams(string SessionId);
/// <summary>A file to attach (protocol 1.1, feature "attachments"): an absolute path the daemon reads.</summary>
public sealed record AttachmentRef(string Path);
public sealed record SessionSendParams(string SessionId, string Text, IReadOnlyList<AttachmentRef>? Attachments = null);
public sealed record TurnCancelParams(string TurnId);
public sealed record ApprovalRespondParams(string ApprovalId, bool Approved);
public sealed record EmptyParams;
public sealed record HistoryDeleteParams(string? ConversationId = null, bool? All = null);
public sealed record UndoListParams(string Scope);
public sealed record UndoApplyParams(string Scope, string? Id = null);

public static class UndoScope
{
    public const string User = "user";
    public const string System = "system";
}

// ------------------------------------------------------------------ results

public sealed record HistoryInfo(bool Enabled, bool Encrypted);
public sealed record ProviderInfo(string Name, string? Model, bool Default);
public sealed record UiSettings(string Frontend, string Hotkey);
public sealed record InitializeResult(int Protocol, string CoreVersion, HistoryInfo History,
                                      IReadOnlyList<ProviderInfo> Providers, bool Privileged, UiSettings Ui,
                                      IReadOnlyList<string>? Features = null)
{
    /// <summary>Protocol 1.1 additions the core announced; an older core announces none.</summary>
    public bool Supports(string feature) => Features?.Contains(feature) == true;
}
public sealed record DisplayTool(string Name, bool IsError);
public sealed record DisplayAttachment(string Name, string MediaType);
public sealed record DisplayMessage(string Role, string Text, IReadOnlyList<DisplayTool> Tools,
                                    IReadOnlyList<DisplayAttachment>? Attachments = null);
public sealed record SessionOpenResult(string SessionId, string? ConversationId, string Provider, string Model,
                                       bool Saved, IReadOnlyList<string> Notices,
                                       IReadOnlyList<DisplayMessage> Messages);
public sealed record SessionSendResult(string TurnId);
public sealed record TurnCancelResult(bool Cancelled);
public sealed record ConversationInfo(string Id, string Title, string Updated, string Provider, string Model,
                                      int Messages, bool Readable);
public sealed record HistoryListResult(IReadOnlyList<ConversationInfo> Conversations);
public sealed record HistoryDeleteResult(int Deleted);
public sealed record UndoEntry(string Id, string Status, string At, string Summary);
public sealed record UndoListResult(IReadOnlyList<UndoEntry> Entries);
public sealed record UndoApplyResult(string Id, string Summary);

// ------------------------------------------------------------------ notifications

/// <summary>A message the daemon sends without being asked.</summary>
public interface ICoreNotification;

public sealed record TurnText(string TurnId, string SessionId, string Text) : ICoreNotification;
public sealed record ProviderSwitched(string TurnId, string SessionId, string From, string To, string Model,
                                      string Reason) : ICoreNotification;
public sealed record ToolStarted(string TurnId, string SessionId, string CallId, string Name, JsonElement Input,
                                 string Decision) : ICoreNotification;
public sealed record ToolFinished(string TurnId, string SessionId, string CallId, bool IsError, string Content)
    : ICoreNotification;
public sealed record ApprovalRequested(string ApprovalId, string TurnId, string SessionId, string Tool, string Tier,
                                       JsonElement Input, string Reason, double TimeoutS) : ICoreNotification;
public sealed record ApprovalClosed(string ApprovalId, string Outcome) : ICoreNotification;
public sealed record TokenUsage(int Input, int Output, int CacheRead, int CacheWrite);
public sealed record TurnCompleted(string TurnId, string SessionId, string StopReason, string Detail, string Provider,
                                   string Model, TokenUsage Usage, string Cost, string? ConversationId)
    : ICoreNotification;
public sealed record TurnFailed(string TurnId, string SessionId, string Code, string Message) : ICoreNotification;

public static class Notifications
{
    public static readonly IReadOnlyDictionary<string, Type> Types = new Dictionary<string, Type>
    {
        ["turn.text"] = typeof(TurnText),
        ["turn.provider_switched"] = typeof(ProviderSwitched),
        ["turn.tool_started"] = typeof(ToolStarted),
        ["turn.tool_finished"] = typeof(ToolFinished),
        ["approval.requested"] = typeof(ApprovalRequested),
        ["approval.closed"] = typeof(ApprovalClosed),
        ["turn.completed"] = typeof(TurnCompleted),
        ["turn.failed"] = typeof(TurnFailed),
    };

    /// <summary>The typed notification, or null for a method this client does not know (a newer
    /// daemon may add some; clients ignore them). Throws JsonException if a known one is malformed.</summary>
    public static ICoreNotification? Parse(string method, JsonElement parameters) =>
        Types.TryGetValue(method, out var type)
            ? (ICoreNotification?)parameters.Deserialize(type, Protocol.Json)
              ?? throw new JsonException($"{method}: params are null")
            : null;
}
