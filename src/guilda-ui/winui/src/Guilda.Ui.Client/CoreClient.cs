// SPDX-License-Identifier: GPL-3.0-or-later
using System.Text.Json;

namespace Guilda.Ui.Client;

/// <summary>Typed calls of protocol version 1 over an <see cref="RpcConnection"/>.</summary>
public sealed class CoreClient(RpcConnection connection)
{
    public RpcConnection Connection { get; } = connection;

    /// <summary>Typed notifications; unknown methods are dropped, malformed ones reported through
    /// <see cref="NotificationError"/>.</summary>
    public event Action<ICoreNotification>? NotificationReceived;

    public event Action<string, Exception>? NotificationError;

    public void Start()
    {
        Connection.NotificationReceived += OnNotification;
        Connection.Start();
    }

    private void OnNotification(string method, JsonElement parameters)
    {
        ICoreNotification? notification;
        try
        {
            notification = Notifications.Parse(method, parameters);
        }
        catch (JsonException exc)
        {
            NotificationError?.Invoke(method, exc);
            return;
        }
        if (notification is not null)
        {
            NotificationReceived?.Invoke(notification);
        }
    }

    public Task<InitializeResult> InitializeAsync(ClientInfo client, CancellationToken ct = default) =>
        Connection.CallAsync<InitializeResult>("initialize", new InitializeParams(Protocol.Version, client), ct);

    public Task<SessionOpenResult> OpenSessionAsync(SessionOpenParams parameters, CancellationToken ct = default) =>
        Connection.CallAsync<SessionOpenResult>("session.open", parameters, ct);

    public Task CloseSessionAsync(string sessionId, CancellationToken ct = default) =>
        Connection.CallAsync("session.close", new SessionCloseParams(sessionId), ct);

    public Task<SessionSendResult> SendAsync(string sessionId, string text, IReadOnlyList<string>? attachments = null,
                                             CancellationToken ct = default) =>
        Connection.CallAsync<SessionSendResult>("session.send", new SessionSendParams(sessionId, text,
            attachments is { Count: > 0 } ? attachments.Select(p => new AttachmentRef(p)).ToList() : null), ct);

    public Task<TurnCancelResult> CancelTurnAsync(string turnId, CancellationToken ct = default) =>
        Connection.CallAsync<TurnCancelResult>("turn.cancel", new TurnCancelParams(turnId), ct);

    public Task RespondApprovalAsync(string approvalId, bool approved, CancellationToken ct = default) =>
        Connection.CallAsync("approval.respond", new ApprovalRespondParams(approvalId, approved), ct);

    public Task<HistoryListResult> ListHistoryAsync(CancellationToken ct = default) =>
        Connection.CallAsync<HistoryListResult>("history.list", new EmptyParams(), ct);

    public Task<HistoryDeleteResult> DeleteConversationAsync(string conversationId, CancellationToken ct = default) =>
        Connection.CallAsync<HistoryDeleteResult>("history.delete", new HistoryDeleteParams(conversationId), ct);

    public Task<HistoryDeleteResult> DeleteAllHistoryAsync(CancellationToken ct = default) =>
        Connection.CallAsync<HistoryDeleteResult>("history.delete", new HistoryDeleteParams(All: true), ct);

    public Task<UndoListResult> ListUndoAsync(string scope, CancellationToken ct = default) =>
        Connection.CallAsync<UndoListResult>("undo.list", new UndoListParams(scope), ct);

    public Task<UndoApplyResult> ApplyUndoAsync(string scope, string? id = null, CancellationToken ct = default) =>
        Connection.CallAsync<UndoApplyResult>("undo.apply", new UndoApplyParams(scope, id), ct);

    public Task ShutdownAsync(CancellationToken ct = default) =>
        Connection.CallAsync("shutdown", new EmptyParams(), ct);
}
