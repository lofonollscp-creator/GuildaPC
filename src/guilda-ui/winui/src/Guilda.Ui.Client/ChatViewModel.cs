// SPDX-License-Identifier: GPL-3.0-or-later
using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Globalization;
using System.Runtime.CompilerServices;
using System.Text.Json;

namespace Guilda.Ui.Client;

public abstract class Observable : INotifyPropertyChanged
{
    public event PropertyChangedEventHandler? PropertyChanged;

    protected bool Set<T>(ref T field, T value, [CallerMemberName] string? name = null)
    {
        if (EqualityComparer<T>.Default.Equals(field, value))
        {
            return false;
        }
        field = value;
        Raise(name);
        return true;
    }

    protected void Raise(string? name) => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));
}

// ------------------------------------------------------------------ what the chat shows

public abstract class ChatItem : Observable;

public sealed class UserMessage(string text, IReadOnlyList<string>? attachments = null) : ChatItem
{
    public string Text { get; } = text;

    /// <summary>The names of the attached files, in order.</summary>
    public IReadOnlyList<string> Attachments { get; } = attachments ?? [];

    /// <summary>One line for the chat, empty without attachments.</summary>
    public string AttachmentsText => Attachments.Count == 0 ? "" : "Attached: " + string.Join(", ", Attachments);
}

public sealed class AssistantMessage : ChatItem
{
    private string _text = "";

    public string Text { get => _text; set => Set(ref _text, value); }
}

public sealed class ToolCall(string callId, string name, string input, string decision) : ChatItem
{
    private string _result = "";
    private bool _isError;
    private bool _finished;

    public string CallId { get; } = callId;
    public string Name { get; } = name;
    public string Input { get; } = input;
    public string Decision { get; } = decision;
    public string Result { get => _result; set => Set(ref _result, value); }
    public bool IsError { get => _isError; set => Set(ref _isError, value); }
    public bool Finished { get => _finished; set => Set(ref _finished, value); }
}

/// <summary>A change waiting for the user. <see cref="Reason"/> is shown whole: for system changes it holds
/// GuildaPrivSvc's plan, which the service will ask about once more in its own Windows dialog.</summary>
public sealed class ApprovalPrompt(string approvalId, string tool, string tier, string reason, string input,
                                   double timeoutSeconds) : ChatItem
{
    public const string Pending = "pending";
    private string _outcome = Pending;
    private bool _answering;

    public string ApprovalId { get; } = approvalId;
    public string Tool { get; } = tool;
    public string Tier { get; } = tier;
    public string Reason { get; } = reason;
    public string Input { get; } = input;
    public double TimeoutSeconds { get; } = timeoutSeconds;
    public bool IsSystemChange => Tier == "T2";

    public string Outcome
    {
        get => _outcome;
        set
        {
            if (Set(ref _outcome, value))
            {
                Raise(nameof(IsPending));
            }
        }
    }

    /// <summary>The buttons are live only while the daemon waits and no answer is on its way.</summary>
    public bool IsPending => _outcome == Pending && !_answering;

    internal bool Answering
    {
        get => _answering;
        set
        {
            if (Set(ref _answering, value))
            {
                Raise(nameof(IsPending));
            }
        }
    }
}

public sealed class Notice(string text, bool isError) : ChatItem
{
    public string Text { get; } = text;
    public bool IsError { get; } = isError;
}

// ------------------------------------------------------------------ one chat session

/// <summary>The state of one chat window, independent of WinUI so it is tested on any OS. Notifications
/// arrive on the connection's reader thread; <c>dispatch</c> runs them on the UI thread.</summary>
public sealed class ChatViewModel : Observable
{
    private readonly CoreClient _client;
    private readonly Action<Action> _dispatch;
    private readonly Dictionary<string, ApprovalPrompt> _approvals = [];
    private readonly Dictionary<string, ToolCall> _tools = [];
    private AssistantMessage? _answer;
    private string? _sessionId;
    private string? _turnId;
    private string? _conversationId;
    private string _provider = "";
    private string _model = "";
    private string _status = "";
    private bool _isBusy;
    private bool _saved;
    private bool _connected = true;

    public ChatViewModel(CoreClient client, Action<Action> dispatch)
    {
        ArgumentNullException.ThrowIfNull(client);
        _client = client;
        _dispatch = dispatch ?? (a => a());
        _client.NotificationReceived += n => _dispatch(() => Handle(n));
        _client.Connection.Closed += _ => _dispatch(OnDisconnected);
    }

    public ObservableCollection<ChatItem> Items { get; } = [];

    /// <summary>The most files one message can carry (the daemon refuses more).</summary>
    public const int MaxAttachments = 10;

    /// <summary>Absolute paths to send with the next message (protocol 1.1, feature "attachments").</summary>
    public ObservableCollection<string> PendingAttachments { get; } = [];

    /// <summary>Whether the connected core accepts attachments; set from its initialize result.</summary>
    public bool SupportsAttachments { get; set; }

    /// <summary>Queue files for the next message: absolute paths only, no duplicates, at most
    /// <see cref="MaxAttachments"/>. Returns how many were added.</summary>
    public int AddAttachments(IEnumerable<string> paths)
    {
        ArgumentNullException.ThrowIfNull(paths);
        if (!SupportsAttachments)
        {
            Items.Add(new Notice("This version of guilda-core cannot receive files.", true));
            return 0;
        }
        var added = 0;
        foreach (var path in paths)
        {
            if (PendingAttachments.Count >= MaxAttachments)
            {
                Items.Add(new Notice($"At most {MaxAttachments} files per message.", true));
                break;
            }
            if (IsAbsolute(path) && !PendingAttachments.Contains(path, StringComparer.OrdinalIgnoreCase))
            {
                PendingAttachments.Add(path);
                added++;
            }
        }
        return added;
    }

    /// <summary>The file name of a Windows or POSIX path, whatever OS this runs on.</summary>
    public static string FileName(string path)
    {
        ArgumentNullException.ThrowIfNull(path);
        var trimmed = path.TrimEnd('\\', '/');
        return trimmed[(trimmed.LastIndexOfAny(['\\', '/']) + 1)..];
    }

    /// <summary>Absolute on Windows (<c>C:\…</c>, <c>\\server\…</c>) or POSIX, whatever OS this runs on.</summary>
    public static bool IsAbsolute(string path)
    {
        ArgumentNullException.ThrowIfNull(path);
        return path.StartsWith('/') || path.StartsWith(@"\\", StringComparison.Ordinal)
            || (path.Length > 2 && char.IsAsciiLetter(path[0]) && path[1] == ':' && path[2] is '\\' or '/');
    }

    /// <summary>Raised when a change needs approval, so the shell can show a toast if the window is hidden.</summary>
    public event Action<ApprovalPrompt>? ApprovalRequested;

    public string? SessionId { get => _sessionId; private set => Set(ref _sessionId, value); }
    public string? ConversationId { get => _conversationId; private set => Set(ref _conversationId, value); }
    public string Provider { get => _provider; private set => Set(ref _provider, value); }
    public string Model { get => _model; private set => Set(ref _model, value); }
    public string Status { get => _status; private set => Set(ref _status, value); }
    public bool IsBusy { get => _isBusy; private set => Set(ref _isBusy, value); }
    public bool Saved { get => _saved; private set => Set(ref _saved, value); }
    public bool Connected { get => _connected; private set => Set(ref _connected, value); }
    public int PendingApprovals => _approvals.Values.Count(a => a.Outcome == ApprovalPrompt.Pending);

    /// <summary>Open a new session (or resume <see cref="SessionOpenParams.ConversationId"/>), closing the
    /// current one. Errors become a notice and false.</summary>
    public async Task<bool> OpenAsync(SessionOpenParams parameters)
    {
        ArgumentNullException.ThrowIfNull(parameters);
        try
        {
            if (SessionId is { } previous)
            {
                await _client.CloseSessionAsync(previous).ConfigureAwait(true);
            }
            var opened = await _client.OpenSessionAsync(parameters).ConfigureAwait(true);
            Reset();
            SessionId = opened.SessionId;
            ConversationId = opened.ConversationId;
            Provider = opened.Provider;
            Model = opened.Model;
            Saved = opened.Saved;
            foreach (var message in opened.Messages)
            {
                if (message.Role == "user")
                {
                    Items.Add(new UserMessage(message.Text, message.Attachments?.Select(a => a.Name).ToList()));
                }
                else
                {
                    foreach (var tool in message.Tools)
                    {
                        Items.Add(new ToolCall("", tool.Name, "", "allowed") { Finished = true, IsError = tool.IsError });
                    }
                    Items.Add(new AssistantMessage { Text = message.Text });
                }
            }
            foreach (var notice in opened.Notices)
            {
                Items.Add(new Notice(notice, false));
            }
            Status = $"{Provider} · {Model}";
            return true;
        }
        catch (Exception exc) when (exc is RpcException or IOException)
        {
            Items.Add(new Notice(exc.Message, true));
            return false;
        }
    }

    private void Reset()
    {
        Items.Clear();
        _approvals.Clear();
        _tools.Clear();
        _answer = null;
        _turnId = null;
        IsBusy = false;
        OnApprovalsChanged();
    }

    public async Task<bool> SendAsync(string text)
    {
        if (string.IsNullOrWhiteSpace(text) || IsBusy || SessionId is null || !Connected)
        {
            return false;
        }
        var files = PendingAttachments.ToList();
        var message = new UserMessage(text, files.Select(FileName).ToList());
        Items.Add(message);
        _answer = null;
        IsBusy = true;
        Status = "thinking…";
        try
        {
            _turnId = (await _client.SendAsync(SessionId, text, files).ConfigureAwait(true)).TurnId;
            PendingAttachments.Clear();
            return true;
        }
        catch (Exception exc) when (exc is RpcException or IOException)
        {
            Items.Remove(message); // nothing was sent: the text and the files stay where the user can fix them
            Items.Add(new Notice(exc.Message, true));
            IsBusy = false;
            Status = "";
            return false;
        }
    }

    public async Task CancelAsync()
    {
        if (_turnId is { } turn)
        {
            try
            {
                await _client.CancelTurnAsync(turn).ConfigureAwait(true);
            }
            catch (Exception exc) when (exc is RpcException or IOException)
            {
                Items.Add(new Notice(exc.Message, true));
            }
        }
    }

    public async Task RespondAsync(ApprovalPrompt prompt, bool approved)
    {
        ArgumentNullException.ThrowIfNull(prompt);
        if (!prompt.IsPending)
        {
            return;
        }
        prompt.Answering = true;
        try
        {
            await _client.RespondApprovalAsync(prompt.ApprovalId, approved).ConfigureAwait(true);
        }
        catch (Exception exc) when (exc is RpcException or IOException)
        {
            // Expired or cancelled meanwhile: approval.closed says how it ended.
            Items.Add(new Notice(exc.Message, true));
        }
        finally
        {
            prompt.Answering = false;
        }
    }

    /// <summary>Undo the latest change of a scope (user files or system). System undos are confirmed again
    /// in GuildaPrivSvc's own dialog, so this can take until the user answers it.</summary>
    public async Task<bool> UndoAsync(string scope)
    {
        try
        {
            var done = await _client.ApplyUndoAsync(scope).ConfigureAwait(true);
            Items.Add(new Notice($"Undone {done.Id}: {done.Summary}", false));
            return true;
        }
        catch (Exception exc) when (exc is RpcException or IOException)
        {
            Items.Add(new Notice(exc.Message, true));
            return false;
        }
    }

    /// <summary>Apply one notification (on the UI thread). Ones for other sessions are ignored.</summary>
    public void Handle(ICoreNotification notification)
    {
        switch (notification)
        {
            case ApprovalClosed closed:
                if (_approvals.TryGetValue(closed.ApprovalId, out var prompt))
                {
                    prompt.Outcome = closed.Outcome;
                    OnApprovalsChanged();
                }
                return;
            case TurnText text when Mine(text.SessionId):
                _answer ??= Add(new AssistantMessage());
                _answer.Text += text.Text;
                return;
            case ProviderSwitched switched when Mine(switched.SessionId):
                Items.Add(new Notice($"{switched.From} failed ({switched.Reason}); continuing with "
                                     + $"{switched.To} · {switched.Model}", false));
                Provider = switched.To;
                Model = switched.Model;
                return;
            case ToolStarted started when Mine(started.SessionId):
                _answer = null; // text after a tool goes into a new bubble
                _tools[started.CallId] = Add(new ToolCall(started.CallId, started.Name, Pretty(started.Input),
                                                          started.Decision));
                return;
            case ToolFinished finished when Mine(finished.SessionId):
                if (_tools.TryGetValue(finished.CallId, out var call))
                {
                    call.Result = finished.Content;
                    call.IsError = finished.IsError;
                    call.Finished = true;
                }
                return;
            case ApprovalRequested asked when Mine(asked.SessionId):
                _answer = null;
                var item = Add(new ApprovalPrompt(asked.ApprovalId, asked.Tool, asked.Tier, asked.Reason,
                                                  Pretty(asked.Input), asked.TimeoutS));
                _approvals[asked.ApprovalId] = item;
                OnApprovalsChanged();
                Status = "waiting for your approval";
                ApprovalRequested?.Invoke(item);
                return;
            case TurnCompleted done when Mine(done.SessionId):
                EndTurn();
                if (done.ConversationId is not null)
                {
                    ConversationId = done.ConversationId;
                }
                if (done.StopReason == "refusal")
                {
                    Items.Add(new Notice($"The model declined: {(done.Detail.Length > 0 ? done.Detail : "no details")}", true));
                }
                else if (done.StopReason == "max_tokens")
                {
                    Items.Add(new Notice("The answer was cut at the token limit.", false));
                }
                Provider = done.Provider;
                Model = done.Model;
                Status = string.Create(CultureInfo.InvariantCulture,
                    $"{done.Provider} · {done.Model} · {done.Usage.Input + done.Usage.CacheRead + done.Usage.CacheWrite} in, {done.Usage.Output} out · {done.Cost}");
                return;
            case TurnFailed failed when Mine(failed.SessionId):
                EndTurn();
                Items.Add(new Notice(failed.Code == "cancelled" ? "Stopped." : failed.Message, failed.Code != "cancelled"));
                Status = "";
                return;
            default:
                return;
        }
    }

    private bool Mine(string sessionId) => sessionId == SessionId;

    private T Add<T>(T item) where T : ChatItem
    {
        Items.Add(item);
        return item;
    }

    private void EndTurn()
    {
        IsBusy = false;
        _turnId = null;
        _answer = null;
    }

    private void OnDisconnected()
    {
        Connected = false;
        EndTurn();
        foreach (var prompt in _approvals.Values.Where(p => p.Outcome == ApprovalPrompt.Pending))
        {
            prompt.Outcome = "cancelled";
        }
        OnApprovalsChanged();
        Items.Add(new Notice("The connection to guilda-core was lost.", true));
        Status = "disconnected";
    }

    private void OnApprovalsChanged() => Raise(nameof(PendingApprovals));

    internal static string Pretty(JsonElement value) =>
        value.ValueKind is JsonValueKind.Undefined ? "" : JsonSerializer.Serialize(value, PrettyJson);

    private static readonly JsonSerializerOptions PrettyJson = new() { WriteIndented = true };
}
