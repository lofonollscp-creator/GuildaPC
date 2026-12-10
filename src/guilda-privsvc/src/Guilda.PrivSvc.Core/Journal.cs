// SPDX-License-Identifier: GPL-3.0-or-later
// Durable records: the undo journal (one JSON file per change) and the hash-chained audit log.
//
// Both live under %ProgramData%\GuildaOS\privsvc, which the installer restricts to SYSTEM and Administrators
// (users can read the audit log). Files are replaced atomically so a crash never leaves half an entry.

using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace Guilda.PrivSvc.Core;

public enum EntryStatus
{
    Applied,
    Failed,
    Undone,
}

public sealed record JournalEntry(
    string Id,
    DateTimeOffset At,
    string Sid,
    string User,
    string Origin,
    Operation Operation,
    string Summary,
    Snapshot Before,
    Snapshot? After,
    EntryStatus Status,
    string RestorePoint,
    string? Error = null,
    string? UndoneBy = null);

public sealed partial class Journal
{
    private readonly string _dir;
    private int _sequence;

    public Journal(string directory)
    {
        _dir = directory;
        Directory.CreateDirectory(_dir);
        _sequence = Directory.EnumerateFiles(_dir, "*.json").Count();
    }

    [GeneratedRegex(@"^\d{8}-\d{6}-\d{5}-[0-9a-f]{6}$", RegexOptions.CultureInvariant)]
    private static partial Regex IdPattern();

    /// <summary>Only well-formed ids reach the file system: no path can be smuggled in through an entry id.</summary>
    public static bool IsValidId(string? id) => id is not null && IdPattern().IsMatch(id);

    public string NewId(DateTimeOffset at)
    {
        _sequence++;
        var suffix = Convert.ToHexStringLower(RandomNumberGenerator.GetBytes(3));
        return string.Create(CultureInfo.InvariantCulture, $"{at:yyyyMMdd-HHmmss}-{_sequence:D5}-{suffix}");
    }

    public void Save(JournalEntry entry)
    {
        ArgumentNullException.ThrowIfNull(entry);
        if (!IsValidId(entry.Id))
        {
            throw new PrivSvcException(ErrorCode.Failed, "invalid journal id");
        }
        AtomicFile.Write(Path.Combine(_dir, entry.Id + ".json"), Protocol.Serialize(entry));
    }

    public JournalEntry? Get(string id)
    {
        if (!IsValidId(id))
        {
            return null;
        }
        var path = Path.Combine(_dir, id + ".json");
        return File.Exists(path) ? JsonSerializer.Deserialize<JournalEntry>(File.ReadAllBytes(path), Protocol.Json) : null;
    }

    /// <summary>The newest entries first.</summary>
    public IReadOnlyList<JournalEntry> Recent(int count) =>
        [.. Directory.EnumerateFiles(_dir, "*.json")
            .Select(Path.GetFileNameWithoutExtension)
            .Where(IsValidId)
            .OrderDescending(StringComparer.Ordinal)
            .Take(count)
            .Select(id => Get(id!)!)];
}

/// <summary>Small persistent state: when the last restore point was made.</summary>
public sealed class StateFile
{
    private readonly string _path;

    public StateFile(string path) => _path = path;

    public DateTimeOffset? LastRestorePoint
    {
        get
        {
            if (!File.Exists(_path))
            {
                return null;
            }
            var node = JsonNode.Parse(File.ReadAllText(_path));
            var text = node?["last_restore_point"]?.GetValue<string>();
            return text is null ? null : DateTimeOffset.Parse(text, CultureInfo.InvariantCulture);
        }
        set
        {
            var json = new JsonObject { ["last_restore_point"] = value?.ToString("O", CultureInfo.InvariantCulture) };
            AtomicFile.Write(_path, Encoding.UTF8.GetBytes(json.ToJsonString()));
        }
    }
}

/// <summary>
/// Append-only audit log. Each line carries the SHA-256 of the previous line and its own hash, so a line that
/// is edited, removed or reordered breaks the chain (<see cref="Verify"/>).
/// </summary>
public sealed class AuditLog
{
    public const string Genesis = "0000000000000000000000000000000000000000000000000000000000000000";
    private readonly string _path;
    private string _previous;
    private long _seq;

    public AuditLog(string path)
    {
        _path = path;
        Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(path))!);
        _previous = Genesis;
        if (File.Exists(path))
        {
            var last = File.ReadLines(path).LastOrDefault(l => l.Length > 0);
            if (last is not null)
            {
                var node = JsonNode.Parse(last)!;
                _previous = node["hash"]!.GetValue<string>();
                _seq = node["seq"]!.GetValue<long>();
            }
        }
    }

    public void Write(DateTimeOffset at, string evt, ClientInfo client, string origin, string summary, string outcome,
        string? entryId = null, string? detail = null)
    {
        ArgumentNullException.ThrowIfNull(client);
        var record = new JsonObject
        {
            ["seq"] = _seq + 1,
            ["at"] = at.ToString("O", CultureInfo.InvariantCulture),
            ["event"] = evt,
            ["sid"] = client.Sid,
            ["user"] = client.User,
            ["session"] = client.SessionId,
            ["origin"] = origin,
            ["summary"] = summary,
            ["outcome"] = outcome,
            ["entry"] = entryId,
            ["detail"] = detail,
            ["prev"] = _previous,
        };
        var hash = Hash(record);
        record["hash"] = hash;
        File.AppendAllText(_path, record.ToJsonString() + "\n", Encoding.UTF8);
        _previous = hash;
        _seq++;
    }

    /// <summary>Check the whole chain; returns the 1-based line of the first broken record, or 0 when intact.</summary>
    public static int Verify(string path)
    {
        var previous = Genesis;
        var line = 0;
        foreach (var text in File.ReadLines(path))
        {
            line++;
            if (text.Length == 0)
            {
                continue;
            }
            JsonObject record;
            try
            {
                record = JsonNode.Parse(text)!.AsObject();
            }
            catch (JsonException)
            {
                return line;
            }
            var stored = record["hash"]?.GetValue<string>();
            record.Remove("hash");
            if (record["prev"]?.GetValue<string>() != previous || stored != Hash(record))
            {
                return line;
            }
            previous = stored;
        }
        return 0;
    }

    private static string Hash(JsonObject record) =>
        Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(record.ToJsonString())));
}

internal static class AtomicFile
{
    public static void Write(string path, byte[] content)
    {
        var temp = path + ".tmp";
        File.WriteAllBytes(temp, content);
        File.Move(temp, path, overwrite: true);
    }
}
