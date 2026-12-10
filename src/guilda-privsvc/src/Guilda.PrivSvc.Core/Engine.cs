// SPDX-License-Identifier: GPL-3.0-or-later
// The request handler: plan, apply (consent, restore point, journal, execute, verify, audit), undo and journal.
//
// Requests are handled one at a time. The caller's identity (ClientInfo) comes from the pipe, never from the
// request body, and every refusal, approval and result is written to the audit log.

using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace Guilda.PrivSvc.Core;

public sealed class Engine
{
    public static readonly TimeSpan RestorePointInterval = TimeSpan.FromHours(24);
    public const int JournalPageSize = 50;
    public static string ServiceVersion => typeof(Engine).Assembly.GetName().Version?.ToString(3) ?? "0";

    private readonly Backends _b;
    private readonly Journal _journal;
    private readonly AuditLog _audit;
    private readonly StateFile _state;
    private readonly Lock _gate = new();

    public Engine(Backends backends, string dataDirectory)
    {
        _b = backends ?? throw new ArgumentNullException(nameof(backends));
        _journal = new Journal(Path.Combine(dataDirectory, "journal"));
        _audit = new AuditLog(Path.Combine(dataDirectory, "audit.jsonl"));
        _state = new StateFile(Path.Combine(dataDirectory, "state.json"));
    }

    public Response Handle(Request request, ClientInfo client)
    {
        ArgumentNullException.ThrowIfNull(request);
        ArgumentNullException.ThrowIfNull(client);
        lock (_gate)
        {
            try
            {
                return request.Action switch
                {
                    RequestAction.Ping => Ok(request) with { ServiceVersion = ServiceVersion },
                    RequestAction.Plan => Ok(request) with { Plan = MakePlan(Op.From(request.Operation, _b), out _) },
                    RequestAction.Apply => Apply(request, client),
                    RequestAction.Undo => Undo(request, client),
                    RequestAction.Journal => Ok(request) with { Entries = [.. _journal.Recent(JournalPageSize).Select(Summarize)] },
                    RequestAction.BuildStatus => Ok(request) with { Build = _b.RequireBuilds().Status() },
                    RequestAction.BuildCancel => CancelBuild(request, client),
                    _ => throw new PrivSvcException(ErrorCode.InvalidRequest, "unknown action"),
                };
            }
            catch (PrivSvcException ex)
            {
                if (request.Action is RequestAction.Apply or RequestAction.Undo && ex.Code is not ErrorCode.Declined)
                {
                    _audit.Write(_b.Clock.Now, $"{request.Action.ToString().ToLowerInvariant()}.refused", client,
                        Rules.SanitizeOrigin(request.Origin), request.Operation?.Kind ?? request.EntryId ?? "", ex.Code.ToString(),
                        detail: ex.Message);
                }
                return Error(request, ex.Code, ex.Message);
            }
        }
    }

    /// <summary>Wraps a request that could not be parsed, so the client still gets a well-formed answer.</summary>
    public static Response Error(string id, ErrorCode code, string message) => new(Protocol.Version, id, false, code, message);

    private static Response Ok(Request r) => new(Protocol.Version, r.Id, true);

    private static Response Error(Request r, ErrorCode code, string message) => Error(r.Id, code, message);

    private Plan MakePlan(Op op, out Snapshot before)
    {
        before = op.Read(_b);
        if (!before.Exists)
        {
            throw new PrivSvcException(ErrorCode.NotFound, "the target no longer exists");
        }
        var changes = op.Diff(before);
        var inverse = op.Inverse(before, out var why);
        var last = _state.LastRestorePoint;
        var restore = !op.NeedsRestorePoint ? "not needed: only GuildaOS's own files change, and the undo is exact"
            : last is { } t && _b.Clock.Now - t < RestorePointInterval
            ? $"a restore point from {t.ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture)} UTC already covers today"
            : "a restore point will be created first";
        return new Plan(op.Summary, changes, changes.Count == 0, inverse?.Summary ?? $"not reversible: {why}", restore,
            Hash(op.ToWire(), before));
    }

    private Response Apply(Request request, ClientInfo client)
    {
        var op = Op.From(request.Operation, _b);
        var plan = MakePlan(op, out var before);
        if (request.PlanHash is null || !CryptographicOperations.FixedTimeEquals(
                Encoding.ASCII.GetBytes(request.PlanHash), Encoding.ASCII.GetBytes(plan.Hash)))
        {
            throw new PrivSvcException(ErrorCode.Conflict, "the system is not as it was when this change was planned: plan it again");
        }
        if (plan.NoChange)
        {
            return Ok(request) with { Plan = plan };
        }
        var origin = Rules.SanitizeOrigin(request.Origin);
        Confirm(client, origin, "Approve a system change", op.Summary, plan.Changes, plan.Undo);

        var restore = op.NeedsRestorePoint ? EnsureRestorePoint(op.Summary) : "not needed";
        var now = _b.Clock.Now;
        var entry = new JournalEntry(_journal.NewId(now), now, client.Sid, client.User, origin, op.ToWire(), op.Summary,
            before, null, EntryStatus.Failed, restore, Error: "interrupted before it finished");
        _journal.Save(entry); // written first: a crash mid-change still leaves the state to restore

        Execute(op, entry.Id, client, origin, () => _journal.Save(entry with { Error = "failed: see the audit log" }));
        _journal.Save(entry with { After = op.Read(_b), Status = EntryStatus.Applied, Error = null });
        _audit.Write(_b.Clock.Now, "apply", client, origin, op.Summary, "applied", entry.Id, restore);
        return Ok(request) with { Plan = plan, EntryId = entry.Id };
    }

    private Response Undo(Request request, ClientInfo client)
    {
        if (!Journal.IsValidId(request.EntryId))
        {
            throw new PrivSvcException(ErrorCode.InvalidArgument, "entry_id is not a journal id");
        }
        var entry = _journal.Get(request.EntryId!) ?? throw new PrivSvcException(ErrorCode.NotFound, $"no journal entry {request.EntryId}");
        if (entry.Status != EntryStatus.Applied)
        {
            throw new PrivSvcException(ErrorCode.Conflict, $"entry {entry.Id} is {entry.Status.ToString().ToLowerInvariant()}: nothing to undo");
        }
        // Re-validated with today's rules: an entry for something that is protected now is not touched.
        var original = Op.From(entry.Operation, _b);
        var inverse = original.Inverse(entry.Before, out var why)
            ?? throw new PrivSvcException(ErrorCode.Denied, $"{entry.Summary} cannot be undone: {why}");
        if (Canonical(original.Read(_b)) != Canonical(entry.After))
        {
            throw new PrivSvcException(ErrorCode.Conflict,
                "that setting has changed since; undoing now would overwrite the newer change, so it is left alone");
        }
        var origin = Rules.SanitizeOrigin(request.Origin);
        Confirm(client, origin, "Approve undoing a system change", $"Undo: {entry.Summary}", inverse.Diff(inverse.Read(_b)), "-");
        var restore = inverse.NeedsRestorePoint ? EnsureRestorePoint("undo " + entry.Summary) : "not needed";
        Execute(inverse, entry.Id, client, origin, () => { });
        _journal.Save(entry with { Status = EntryStatus.Undone, UndoneBy = client.User });
        _audit.Write(_b.Clock.Now, "undo", client, origin, inverse.Summary, "undone", entry.Id, restore);
        return Ok(request) with { EntryId = entry.Id };
    }

    private Response CancelBuild(Request request, ClientInfo client)
    {
        var cancelled = _b.RequireBuilds().Cancel();
        _audit.Write(_b.Clock.Now, "build.cancel", client, Rules.SanitizeOrigin(request.Origin), "cancel the ISO build",
            cancelled ? "cancelling" : "nothing running");
        return Ok(request) with { Build = _b.RequireBuilds().Status() };
    }

    private void Execute(Op op, string entryId, ClientInfo client, string origin, Action onFailure)
    {
        string? failure = null;
        try
        {
            op.Apply(_b);
            if (!op.Verify(_b))
            {
                failure = "the change did not take effect";
            }
        }
#pragma warning disable CA1031 // any backend failure becomes a reported, audited failure
        catch (Exception ex) when (ex is not OutOfMemoryException)
#pragma warning restore CA1031
        {
            failure = ex.Message;
        }
        if (failure is not null)
        {
            onFailure();
            _audit.Write(_b.Clock.Now, "execute", client, origin, op.Summary, "failed", entryId, failure);
            throw new PrivSvcException(ErrorCode.Failed, $"{op.Summary}: {failure}");
        }
    }

    private void Confirm(ClientInfo client, string origin, string title, string summary, IReadOnlyList<Change> changes, string undo)
    {
        var text = new StringBuilder();
        text.AppendLine(summary).AppendLine();
        const int Shown = 25;
        foreach (var c in changes.Take(Shown))
        {
            text.AppendLine(CultureInfo.InvariantCulture, $"• {c.Target}: {c.Before} → {c.After}");
        }
        if (changes.Count > Shown)
        {
            text.AppendLine(CultureInfo.InvariantCulture, $"• … and {changes.Count - Shown} more");
        }
        text.AppendLine().AppendLine(CultureInfo.InvariantCulture, $"Undo: {undo}");
        text.AppendLine(CultureInfo.InvariantCulture, $"Requested by {client.User}, origin: {origin}").AppendLine();
        text.Append("Allow this change? If you did not ask for it, choose No.");
        if (!_b.Consent.Ask(client, $"GuildaOS — {title}", text.ToString()))
        {
            _audit.Write(_b.Clock.Now, "consent", client, origin, summary, "declined");
            throw new PrivSvcException(ErrorCode.Declined, "the change was not approved at the consent prompt");
        }
        _audit.Write(_b.Clock.Now, "consent", client, origin, summary, "approved");
    }

    private string EnsureRestorePoint(string summary)
    {
        var now = _b.Clock.Now;
        if (_state.LastRestorePoint is { } last && now - last < RestorePointInterval)
        {
            return $"covered by the restore point of {last.ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture)} UTC";
        }
        var description = "GuildaOS: before " + summary;
        var result = _b.RestorePoints.Create(description.Length <= 64 ? description : description[..63] + "…");
        switch (result.Outcome)
        {
            case RestorePointOutcome.Created:
            case RestorePointOutcome.AlreadyToday: // Windows already made one in the last 24 h
                _state.LastRestorePoint = now;
                return result.Outcome == RestorePointOutcome.Created ? "restore point created" : $"restore point: {result.Detail}";
            default:
                // The exact undo still exists; the missing safety net is reported, not hidden.
                return $"no restore point: {result.Detail}";
        }
    }

    private static JournalSummary Summarize(JournalEntry e) =>
        new(e.Id, e.At, e.User, e.Summary, e.Status.ToString().ToLowerInvariant());

    private static string Canonical(Snapshot? s) => JsonSerializer.Serialize(s, Protocol.Json);

    private static string Hash(Operation op, Snapshot before) =>
        Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(
            JsonSerializer.Serialize(op, Protocol.Json) + "\n" + Canonical(before))));
}
