// SPDX-License-Identifier: GPL-3.0-or-later
// Plan, apply, undo, consent, restore points, journal and audit, end to end through the engine.

using Guilda.PrivSvc.Core;

namespace Guilda.PrivSvc.Tests;

public sealed class EngineTests : IDisposable
{
    private readonly World _w = new();

    public void Dispose() => _w.Dispose();

    private static Operation SetPolicy(string value = "1", string name = "BackgroundModeEnabled") =>
        new(Op.RegistrySet, Path: @"HKLM\SOFTWARE\Policies\BraveSoftware\Brave", ValueName: name,
            ValueType: RegistryValueKind.Dword, Data: value);

    [Fact]
    public void Ping_reports_the_version()
    {
        var r = _w.Send(RequestAction.Ping);
        Assert.True(r.Ok);
        Assert.False(string.IsNullOrEmpty(r.ServiceVersion));
    }

    [Fact]
    public void Plan_shows_the_diff_the_undo_and_the_restore_point_without_changing_anything()
    {
        var plan = _w.Plan(SetPolicy());
        Assert.False(plan.NoChange);
        var change = Assert.Single(plan.Changes);
        Assert.Equal(@"HKLM\SOFTWARE\Policies\BraveSoftware\Brave : BackgroundModeEnabled", change.Target);
        Assert.Equal("(not set)", change.Before);
        Assert.Equal("DWORD 1", change.After);
        Assert.StartsWith(@"Delete HKLM\SOFTWARE\Policies\BraveSoftware\Brave", plan.Undo, StringComparison.Ordinal);
        Assert.Equal("a restore point will be created first", plan.RestorePoint);
        Assert.Equal(64, plan.Hash.Length);
        Assert.False(_w.Registry.KeyExists(@"SOFTWARE\Policies\BraveSoftware"));
        Assert.Empty(_w.Consent.Asked);
    }

    [Fact]
    public void Apply_asks_consent_makes_a_restore_point_journals_and_audits()
    {
        var r = _w.Apply(SetPolicy());
        Assert.True(r.Ok, r.Message);
        Assert.Equal((ulong)1, _w.Registry.ReadValue(@"SOFTWARE\Policies\BraveSoftware\Brave", "BackgroundModeEnabled")?.Number);

        var (client, title, text) = Assert.Single(_w.Consent.Asked);
        Assert.Equal(_w.Client, client);
        Assert.Contains("Approve a system change", title, StringComparison.Ordinal);
        Assert.Contains("(not set) → DWORD 1", text, StringComparison.Ordinal);
        Assert.Contains("origin: guilda chat", text, StringComparison.Ordinal);
        Assert.Single(_w.RestorePoints.Created);

        var entries = _w.Send(RequestAction.Journal).Entries!;
        var entry = Assert.Single(entries);
        Assert.Equal(r.EntryId, entry.Id);
        Assert.Equal("applied", entry.Status);
        Assert.Equal(@"PC\ana", entry.User);

        var audit = File.ReadAllLines(_w.AuditPath);
        Assert.Contains(audit, l => l.Contains("\"event\":\"consent\"", StringComparison.Ordinal) && l.Contains("approved", StringComparison.Ordinal));
        Assert.Contains(audit, l => l.Contains("\"event\":\"apply\"", StringComparison.Ordinal) && l.Contains(r.EntryId!, StringComparison.Ordinal));
        Assert.Equal(0, AuditLog.Verify(_w.AuditPath));
    }

    [Fact]
    public void Only_one_restore_point_a_day()
    {
        Assert.True(_w.Apply(SetPolicy("1")).Ok);
        Assert.Contains("already covers today", _w.Plan(SetPolicy("2")).RestorePoint, StringComparison.Ordinal);
        Assert.True(_w.Apply(SetPolicy("2")).Ok);
        Assert.Single(_w.RestorePoints.Created);
        _w.Clock.Now = _w.Clock.Now.AddHours(25);
        _w.Restart(); // the date survives a restart
        Assert.True(_w.Apply(SetPolicy("3")).Ok);
        Assert.Equal(2, _w.RestorePoints.Created.Count);
    }

    [Fact]
    public void A_missing_restore_point_is_reported_not_hidden()
    {
        _w.RestorePoints.Outcome = RestorePointOutcome.Unavailable;
        Assert.True(_w.Apply(SetPolicy()).Ok);
        Assert.Contains(File.ReadAllLines(_w.AuditPath), l => l.Contains("no restore point: System Restore is off", StringComparison.Ordinal));
        // Not recorded as made: the next change tries again.
        Assert.Equal("a restore point will be created first", _w.Plan(SetPolicy("5")).RestorePoint);
    }

    [Fact]
    public void Windows_frequency_limit_counts_as_today()
    {
        _w.RestorePoints.Outcome = RestorePointOutcome.AlreadyToday;
        Assert.True(_w.Apply(SetPolicy()).Ok);
        Assert.Contains("already covers today", _w.Plan(SetPolicy("7")).RestorePoint, StringComparison.Ordinal);
    }

    [Fact]
    public void Apply_needs_the_hash_of_the_current_plan()
    {
        var stale = _w.Plan(SetPolicy());
        _w.Registry.WriteValue(@"SOFTWARE\Policies\BraveSoftware\Brave", "BackgroundModeEnabled",
            new RegValue(RegistryValueKind.Dword, Number: 0)); // someone changed it meanwhile
        var r = _w.Send(RequestAction.Apply, SetPolicy(), stale.Hash);
        Assert.Equal(ErrorCode.Conflict, r.Error);
        Assert.Equal(ErrorCode.Conflict, _w.Send(RequestAction.Apply, SetPolicy()).Error); // no hash at all
        Assert.Empty(_w.Consent.Asked);
    }

    [Fact]
    public void Nothing_to_do_needs_no_consent()
    {
        _w.Registry.WriteValue(@"SOFTWARE\Policies\BraveSoftware\Brave", "BackgroundModeEnabled",
            new RegValue(RegistryValueKind.Dword, Number: 1));
        var r = _w.Apply(SetPolicy());
        Assert.True(r.Ok);
        Assert.True(r.Plan!.NoChange);
        Assert.Null(r.EntryId);
        Assert.Empty(_w.Consent.Asked);
    }

    [Fact]
    public void Declined_consent_changes_nothing_and_is_audited()
    {
        _w.Consent.Answer = false;
        var r = _w.Apply(SetPolicy());
        Assert.Equal(ErrorCode.Declined, r.Error);
        Assert.Null(_w.Registry.ReadValue(@"SOFTWARE\Policies\BraveSoftware\Brave", "BackgroundModeEnabled"));
        Assert.Empty(_w.RestorePoints.Created);
        Assert.Empty(_w.Send(RequestAction.Journal).Entries!);
        Assert.Contains(File.ReadAllLines(_w.AuditPath), l => l.Contains("declined", StringComparison.Ordinal));
    }

    [Fact]
    public void Undo_restores_and_removes_the_keys_the_change_created()
    {
        _w.Registry.WriteValue(@"SOFTWARE\Policies\Other", "Keep", new RegValue(RegistryValueKind.String, Text: "x"));
        var r = _w.Apply(SetPolicy());
        var plan = _w.Plan(SetPolicy("2"));
        Assert.Contains("DWORD 1", plan.Changes[0].Before, StringComparison.Ordinal);

        var undo = _w.Send(RequestAction.Undo, entry: r.EntryId);
        Assert.True(undo.Ok, undo.Message);
        Assert.False(_w.Registry.KeyExists(@"SOFTWARE\Policies\BraveSoftware"));
        Assert.True(_w.Registry.KeyExists(@"SOFTWARE\Policies\Other"));
        Assert.Equal("undone", _w.Send(RequestAction.Journal).Entries![0].Status);
        Assert.Contains("Undo:", _w.Consent.Asked[^1].Text, StringComparison.Ordinal);

        var again = _w.Send(RequestAction.Undo, entry: r.EntryId);
        Assert.Equal(ErrorCode.Conflict, again.Error);
        Assert.Equal(0, AuditLog.Verify(_w.AuditPath));
    }

    [Fact]
    public void Undo_keeps_keys_that_already_existed_or_are_not_empty()
    {
        _w.Registry.WriteValue(@"SOFTWARE\Policies\BraveSoftware\Brave", "Other", new RegValue(RegistryValueKind.Dword, Number: 3));
        var r = _w.Apply(SetPolicy());
        Assert.True(_w.Send(RequestAction.Undo, entry: r.EntryId).Ok);
        Assert.True(_w.Registry.KeyExists(@"SOFTWARE\Policies\BraveSoftware\Brave"));
        Assert.Null(_w.Registry.ReadValue(@"SOFTWARE\Policies\BraveSoftware\Brave", "BackgroundModeEnabled"));
    }

    [Fact]
    public void Undo_of_an_overwrite_puts_the_old_value_back()
    {
        _w.Registry.WriteValue(@"SOFTWARE\Policies\BraveSoftware\Brave", "BackgroundModeEnabled",
            new RegValue(RegistryValueKind.String, Text: "old"));
        var r = _w.Apply(SetPolicy());
        Assert.True(_w.Send(RequestAction.Undo, entry: r.EntryId).Ok);
        Assert.Equal("old", _w.Registry.ReadValue(@"SOFTWARE\Policies\BraveSoftware\Brave", "BackgroundModeEnabled")?.Text);
    }

    [Fact]
    public void Undo_refuses_to_overwrite_a_newer_change()
    {
        var r = _w.Apply(SetPolicy("1"));
        _w.Registry.WriteValue(@"SOFTWARE\Policies\BraveSoftware\Brave", "BackgroundModeEnabled",
            new RegValue(RegistryValueKind.Dword, Number: 42));
        var undo = _w.Send(RequestAction.Undo, entry: r.EntryId);
        Assert.Equal(ErrorCode.Conflict, undo.Error);
        Assert.Equal((ulong)42, _w.Registry.ReadValue(@"SOFTWARE\Policies\BraveSoftware\Brave", "BackgroundModeEnabled")?.Number);
    }

    [Theory]
    [InlineData("../../etc")]
    [InlineData(@"..\..\journal\x")]
    [InlineData("20261210-090000-00001-zzzzzz")]
    [InlineData(null)]
    public void Undo_only_takes_well_formed_ids(string? id) =>
        Assert.Equal(ErrorCode.InvalidArgument, _w.Send(RequestAction.Undo, entry: id).Error);

    [Fact]
    public void Undo_of_an_unknown_entry()
    {
        Assert.Equal(ErrorCode.NotFound, _w.Send(RequestAction.Undo, entry: "20261210-090000-00001-abcdef").Error);
        Assert.Null(new Journal(Path.Combine(_w.Dir, "journal")).Get("not-an-id"));
    }

    [Fact]
    public void Undo_declined_leaves_the_change_in_place()
    {
        var r = _w.Apply(SetPolicy());
        _w.Consent.Answer = false;
        Assert.Equal(ErrorCode.Declined, _w.Send(RequestAction.Undo, entry: r.EntryId).Error);
        Assert.Equal("applied", _w.Send(RequestAction.Journal).Entries![0].Status);
    }

    [Fact]
    public void Services_start_stop_and_start_type_with_undo()
    {
        _w.Services.Add("Spooler", ServiceState.Running, StartType.Automatic);
        var stop = _w.Apply(new Operation(Op.ServiceStop, Name: "spooler"));
        Assert.True(stop.Ok, stop.Message);
        Assert.Equal(ServiceState.Stopped, _w.Services.All["Spooler"].State);
        Assert.Contains("Stop the service Spooler display (Spooler)", _w.Consent.Asked[^1].Text, StringComparison.Ordinal);

        var type = _w.Apply(new Operation(Op.ServiceSetStart, Name: "Spooler", StartType: StartType.Disabled));
        Assert.True(type.Ok, type.Message);
        Assert.Equal(StartType.Disabled, _w.Services.All["Spooler"].StartType);

        Assert.True(_w.Send(RequestAction.Undo, entry: type.EntryId).Ok);
        Assert.Equal(StartType.Automatic, _w.Services.All["Spooler"].StartType);
        Assert.True(_w.Send(RequestAction.Undo, entry: stop.EntryId).Ok);
        Assert.Equal(ServiceState.Running, _w.Services.All["Spooler"].State);

        var start = _w.Apply(new Operation(Op.ServiceStart, Name: "Spooler"));
        Assert.True(start.Plan!.NoChange); // already running
    }

    [Theory]
    [InlineData(Op.ServiceStop, "WinDefend")]
    [InlineData(Op.ServiceStop, "mpssvc")]
    [InlineData(Op.ServiceStop, "wuauserv")]
    [InlineData(Op.ServiceStop, "GuildaPrivSvc")]
    [InlineData(Op.ServiceSetStart, "BITS")]
    [InlineData(Op.ServiceSetStart, "sppsvc")]
    public void Protected_services_are_never_stopped_or_reconfigured(string kind, string name)
    {
        _w.Services.Add(name, ServiceState.Running, StartType.Automatic);
        var op = new Operation(kind, Name: name, StartType: kind == Op.ServiceSetStart ? StartType.Disabled : null);
        Assert.Equal(ErrorCode.Denied, _w.Send(RequestAction.Plan, op).Error);
        Assert.Equal(ErrorCode.Denied, _w.Send(RequestAction.Apply, op, "x").Error);
        Assert.Contains(File.ReadAllLines(_w.AuditPath), l => l.Contains("apply.refused", StringComparison.Ordinal));
    }

    [Fact]
    public void A_protected_service_may_be_started_but_that_is_not_undone()
    {
        _w.Services.Add("WinDefend", ServiceState.Stopped, StartType.Automatic);
        var plan = _w.Plan(new Operation(Op.ServiceStart, Name: "WinDefend"));
        Assert.StartsWith("not reversible: 'WinDefend' is protected", plan.Undo, StringComparison.Ordinal);
        var r = _w.Apply(new Operation(Op.ServiceStart, Name: "WinDefend"));
        Assert.True(r.Ok);
        Assert.Equal(ErrorCode.Denied, _w.Send(RequestAction.Undo, entry: r.EntryId).Error);
        Assert.Equal(ServiceState.Running, _w.Services.All["WinDefend"].State);
    }

    [Fact]
    public void Drivers_and_unknown_services_are_refused()
    {
        _w.Services.Add("tcpip", driver: true);
        Assert.Equal(ErrorCode.Denied, _w.Send(RequestAction.Plan, new Operation(Op.ServiceStop, Name: "tcpip")).Error);
        Assert.Equal(ErrorCode.NotFound, _w.Send(RequestAction.Plan, new Operation(Op.ServiceStop, Name: "nope")).Error);
    }

    [Fact]
    public void A_backend_failure_is_journaled_audited_and_reported()
    {
        _w.Services.Add("Spooler", ServiceState.Running);
        _w.Services.FailNext = true;
        var r = _w.Apply(new Operation(Op.ServiceStop, Name: "Spooler"));
        Assert.Equal(ErrorCode.Failed, r.Error);
        Assert.Contains("access denied by the fake", r.Message, StringComparison.Ordinal);
        Assert.Equal("failed", _w.Send(RequestAction.Journal).Entries![0].Status);
        Assert.Contains(File.ReadAllLines(_w.AuditPath), l => l.Contains("\"outcome\":\"failed\"", StringComparison.Ordinal));
        var id = _w.Send(RequestAction.Journal).Entries![0].Id;
        Assert.Equal(ErrorCode.Conflict, _w.Send(RequestAction.Undo, entry: id).Error);
    }

    [Fact]
    public void A_change_that_does_not_take_effect_is_a_failure()
    {
        _w.Services.Add("Spooler", ServiceState.Running);
        _w.Services.IgnoreNext = true;
        var r = _w.Apply(new Operation(Op.ServiceStop, Name: "Spooler"));
        Assert.Equal(ErrorCode.Failed, r.Error);
        Assert.Contains("did not take effect", r.Message, StringComparison.Ordinal);
    }

    [Fact]
    public void A_failed_undo_is_reported_and_the_entry_stays_applied()
    {
        _w.Services.Add("Spooler", ServiceState.Running);
        var r = _w.Apply(new Operation(Op.ServiceStop, Name: "Spooler"));
        _w.Services.FailNext = true;
        Assert.Equal(ErrorCode.Failed, _w.Send(RequestAction.Undo, entry: r.EntryId).Error);
        Assert.Equal("applied", _w.Send(RequestAction.Journal).Entries![0].Status);
    }

    [Fact]
    public void Winget_install_and_uninstall_with_undo()
    {
        var install = _w.Apply(new Operation(Op.WingetInstall, PackageId: "VideoLAN.VLC"));
        Assert.True(install.Ok, install.Message);
        Assert.Equal("install VideoLAN.VLC ", _w.Winget.Calls[^1]);
        Assert.True(_w.Send(RequestAction.Undo, entry: install.EntryId).Ok);
        Assert.Equal("uninstall VideoLAN.VLC", _w.Winget.Calls[^1]);

        _w.Winget.Installed["Git.Git"] = "2.52.0";
        var remove = _w.Apply(new Operation(Op.WingetUninstall, PackageId: "Git.Git"));
        Assert.True(remove.Ok);
        Assert.True(_w.Send(RequestAction.Undo, entry: remove.EntryId).Ok);
        Assert.Equal("install Git.Git 2.52.0", _w.Winget.Calls[^1]);

        var pinned = _w.Apply(new Operation(Op.WingetInstall, PackageId: "Git.Git", Version: "2.53.0"));
        Assert.True(pinned.Ok);
        Assert.True(_w.Send(RequestAction.Undo, entry: pinned.EntryId).Ok);
        Assert.Equal("2.52.0", _w.Winget.Installed["Git.Git"]);

        Assert.True(_w.Apply(new Operation(Op.WingetInstall, PackageId: "Git.Git")).Plan!.NoChange);
        Assert.True(_w.Apply(new Operation(Op.WingetUninstall, PackageId: "Not.Installed")).Plan!.NoChange);
    }

    [Fact]
    public void Protected_packages_are_never_uninstalled_even_by_undo()
    {
        Assert.Equal(ErrorCode.Denied, _w.Send(RequestAction.Plan, new Operation(Op.WingetUninstall, PackageId: "Microsoft.EdgeWebView2Runtime")).Error);
        var plan = _w.Plan(new Operation(Op.WingetInstall, PackageId: "Microsoft.PowerShell"));
        Assert.StartsWith("not reversible", plan.Undo, StringComparison.Ordinal);
    }

    [Fact]
    public void Registry_delete_value_and_its_undo()
    {
        _w.Registry.WriteValue(@"SOFTWARE\Policies\Google\Chrome", "HomepageLocation", new RegValue(RegistryValueKind.String, Text: "https://x"));
        var op = new Operation(Op.RegistryDeleteValue, Path: @"HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Google\Chrome", ValueName: "HomepageLocation");
        var r = _w.Apply(op);
        Assert.True(r.Ok, r.Message);
        Assert.Null(_w.Registry.ReadValue(@"SOFTWARE\Policies\Google\Chrome", "HomepageLocation"));
        Assert.True(_w.Send(RequestAction.Undo, entry: r.EntryId).Ok);
        Assert.Equal("https://x", _w.Registry.ReadValue(@"SOFTWARE\Policies\Google\Chrome", "HomepageLocation")?.Text);
        Assert.True(_w.Apply(new Operation(Op.RegistryDeleteValue, Path: @"HKLM\SOFTWARE\Policies\Google\Chrome", ValueName: "Missing")).Plan!.NoChange);
    }

    [Fact]
    public void Writes_never_go_through_a_registry_link()
    {
        _w.Registry.WriteValue(@"SOFTWARE\Policies\Evil", "x", new RegValue(RegistryValueKind.Dword, Number: 1));
        _w.Registry.Links.Add(@"SOFTWARE\Policies\Evil");
        var op = new Operation(Op.RegistrySet, Path: @"HKLM\SOFTWARE\Policies\Evil\Sub", ValueName: "v", ValueType: RegistryValueKind.Dword, Data: "1");
        Assert.Equal(ErrorCode.Denied, _w.Send(RequestAction.Plan, op).Error);
    }

    [Fact]
    public void Every_value_type_round_trips()
    {
        Operation[] ops =
        [
            new(Op.RegistrySet, Path: @"HKLM\SOFTWARE\Policies\T", ValueName: "s", ValueType: RegistryValueKind.String, Data: "héllo"),
            new(Op.RegistrySet, Path: @"HKLM\SOFTWARE\Policies\T", ValueName: "e", ValueType: RegistryValueKind.ExpandString, Data: "%ProgramFiles%\\x"),
            new(Op.RegistrySet, Path: @"HKLM\SOFTWARE\Policies\T", ValueName: "q", ValueType: RegistryValueKind.Qword, Data: "0xFFFFFFFFFF"),
            new(Op.RegistrySet, Path: @"HKLM\SOFTWARE\Policies\T", ValueName: "m", ValueType: RegistryValueKind.MultiString, Lines: ["a", "b"]),
        ];
        foreach (var op in ops)
        {
            var r = _w.Apply(op);
            Assert.True(r.Ok, r.Message);
        }
        Assert.Equal((ulong)0xFFFFFFFFFF, _w.Registry.ReadValue(@"SOFTWARE\Policies\T", "q")?.Number);
        Assert.Equal("MULTI_SZ [\"a\", \"b\"]", _w.Registry.ReadValue(@"SOFTWARE\Policies\T", "m")?.Display);
        Assert.Equal("EXPAND_SZ \"%ProgramFiles%\\x\"", _w.Registry.ReadValue(@"SOFTWARE\Policies\T", "e")?.Display);
    }

    [Fact]
    public void Journal_survives_a_restart_and_lists_newest_first()
    {
        var first = _w.Apply(SetPolicy("1"));
        _w.Clock.Now = _w.Clock.Now.AddMinutes(1);
        var second = _w.Apply(SetPolicy("2"));
        _w.Restart();
        var entries = _w.Send(RequestAction.Journal).Entries!;
        Assert.Equal([second.EntryId, first.EntryId], entries.Select(e => e.Id));
        Assert.True(_w.Send(RequestAction.Undo, entry: second.EntryId).Ok);
        Assert.Equal(0, AuditLog.Verify(_w.AuditPath));
    }

    [Fact]
    public void Unknown_action_value_is_an_invalid_request()
    {
        var r = _w.Engine.Handle(new Request(Protocol.Version, "x", (RequestAction)99), _w.Client);
        Assert.Equal(ErrorCode.InvalidRequest, r.Error);
        Assert.Equal(ErrorCode.InvalidRequest, _w.Send(RequestAction.Plan).Error); // no operation
        Assert.False(Engine.Error("y", ErrorCode.Unauthorized, "no").Ok);
    }
}
