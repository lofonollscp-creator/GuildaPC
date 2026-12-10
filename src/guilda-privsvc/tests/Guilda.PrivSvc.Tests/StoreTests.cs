// SPDX-License-Identifier: GPL-3.0-or-later
// Journal, state file and the hash-chained audit log on disk.

using Guilda.PrivSvc.Core;

namespace Guilda.PrivSvc.Tests;

public sealed class StoreTests : IDisposable
{
    private readonly string _dir = Path.Combine(Path.GetTempPath(), "guilda-store-" + Guid.NewGuid().ToString("N"));
    private readonly ClientInfo _client = new("S-1-5-21-9", @"PC\bo", 2);
    private static readonly DateTimeOffset At = new(2026, 12, 10, 9, 0, 0, TimeSpan.Zero);

    public StoreTests() => Directory.CreateDirectory(_dir);

    public void Dispose() => Directory.Delete(_dir, recursive: true);

    private string WriteAudit(int lines)
    {
        var path = Path.Combine(_dir, "audit.jsonl");
        var log = new AuditLog(path);
        for (var i = 0; i < lines; i++)
        {
            log.Write(At.AddMinutes(i), "apply", _client, "chat", $"change {i}", "ok");
        }
        return path;
    }

    [Fact]
    public void An_intact_chain_verifies_also_after_reopening()
    {
        var path = WriteAudit(3);
        new AuditLog(path).Write(At, "undo", _client, "chat", "s", "ok", "e", "d");
        Assert.Equal(0, AuditLog.Verify(path));
        Assert.Equal(4, File.ReadAllLines(path).Length);
        Assert.Contains("\"seq\":4", File.ReadAllLines(path)[3], StringComparison.Ordinal);
    }

    [Fact]
    public void An_edited_line_breaks_the_chain_there()
    {
        var path = WriteAudit(4);
        var lines = File.ReadAllLines(path);
        lines[2] = lines[2].Replace("change 2", "change X", StringComparison.Ordinal);
        File.WriteAllLines(path, lines);
        Assert.Equal(3, AuditLog.Verify(path));
    }

    [Fact]
    public void A_removed_or_reordered_line_breaks_the_chain()
    {
        var path = WriteAudit(4);
        var lines = File.ReadAllLines(path).ToList();
        File.WriteAllLines(path, lines.Where((_, i) => i != 1));
        Assert.Equal(2, AuditLog.Verify(path));
        File.WriteAllLines(path, [lines[1], lines[0], lines[2]]);
        Assert.Equal(1, AuditLog.Verify(path));
    }

    [Fact]
    public void Garbage_and_a_missing_hash_are_breaks_but_blank_lines_are_not()
    {
        var path = WriteAudit(2);
        var lines = File.ReadAllLines(path);
        File.WriteAllLines(path, [lines[0], "", lines[1]]);
        Assert.Equal(0, AuditLog.Verify(path));
        File.WriteAllLines(path, [lines[0], "{not json"]);
        Assert.Equal(2, AuditLog.Verify(path));
        File.WriteAllLines(path, [lines[0][..lines[0].IndexOf(",\"hash\"", StringComparison.Ordinal)] + "}"]);
        Assert.Equal(1, AuditLog.Verify(path));
    }

    [Fact]
    public void Audit_write_needs_a_client() =>
        Assert.Throws<ArgumentNullException>(() => new AuditLog(Path.Combine(_dir, "a.jsonl")).Write(At, "x", null!, "o", "s", "ok"));

    [Fact]
    public void Journal_ids_are_ordered_unique_and_checked()
    {
        var journal = new Journal(Path.Combine(_dir, "j"));
        var a = journal.NewId(At);
        var b = journal.NewId(At);
        Assert.NotEqual(a, b);
        Assert.True(string.CompareOrdinal(a, b) < 0);
        Assert.Matches(@"^20261210-090000-0000[12]-[0-9a-f]{6}$", a);
        Assert.Throws<ArgumentNullException>(() => journal.Save(null!));
        var bad = new JournalEntry("../x", At, "s", "u", "o", new Operation("k"), "s", new Snapshot(), null,
            EntryStatus.Applied, "");
        Assert.Equal(ErrorCode.Failed, Assert.Throws<PrivSvcException>(() => journal.Save(bad)).Code);
        Assert.Empty(journal.Recent(10));
    }

    [Fact]
    public void State_file_round_trips_and_clears()
    {
        var state = new StateFile(Path.Combine(_dir, "state.json"));
        Assert.Null(state.LastRestorePoint);
        state.LastRestorePoint = At;
        Assert.Equal(At, new StateFile(Path.Combine(_dir, "state.json")).LastRestorePoint);
        state.LastRestorePoint = null;
        Assert.Null(state.LastRestorePoint);
    }

    [Fact]
    public void Engine_needs_backends() =>
        Assert.Throws<ArgumentNullException>(() => new Engine(null!, _dir));
}
