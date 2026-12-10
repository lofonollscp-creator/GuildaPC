// SPDX-License-Identifier: GPL-3.0-or-later
// W9 (ADR-0018): overlay.apply / overlay.remove and iso.rebuild through the engine, and the build job.

using System.Security.Cryptography;
using System.Text;
using Guilda.PrivSvc.Core;

namespace Guilda.PrivSvc.Tests;

public sealed class LocalOperationsTests : IDisposable
{
    private const string Pkg = "Guilda.Local.MyTools";
    private readonly World _w = new();

    public void Dispose() => _w.Dispose();

    private static OverlayFile File(string path, string text) => File(path, Encoding.UTF8.GetBytes(text));

    private static OverlayFile File(string path, byte[] bytes) =>
        new(path, Convert.ToHexStringLower(SHA256.HashData(bytes)), Convert.ToBase64String(bytes));

    private static Operation Apply(params OverlayFile[] files) =>
        new(Op.OverlayApply, Version: "1.0.0", Package: Pkg, Commit: new string('a', 40),
            Files: files.Length > 0 ? files : [File("package.psd1", "@{ Name = 'Guilda.Local.MyTools' }"), File("files/a.txt", "a")]);

    private static Operation Rebuild(params string[] packages) =>
        new(Op.IsoRebuild, SourceIso: @"D:\iso\Win11_26H2_Spanish_x64.iso", Edition: "Windows 11 Pro", Packages: packages);

    [Fact]
    public void Overlay_apply_plans_without_a_restore_point_asks_and_writes_the_files()
    {
        var plan = _w.Plan(Apply());
        Assert.Equal(2, plan.Changes.Count);
        Assert.Contains(plan.Changes, c => c.Target == @"overlay\Guilda.Local.MyTools\package.psd1" && c.Before == "absent");
        Assert.StartsWith("not needed", plan.RestorePoint, StringComparison.Ordinal);
        Assert.Equal("Remove the local package Guilda.Local.MyTools from this PC's GuildaOS overlay", plan.Undo);

        var r = _w.Apply(Apply());
        Assert.True(r.Ok, r.Message);
        Assert.Equal(2, _w.Overlay.Packages[Pkg].Count);
        Assert.Empty(_w.RestorePoints.Created);
        var (_, _, text) = Assert.Single(_w.Consent.Asked);
        Assert.Contains("Guilda.Local.MyTools 1.0.0", text, StringComparison.Ordinal);
        Assert.Contains("commit aaaaaaaaaaaa", text, StringComparison.Ordinal);
        Assert.True(_w.Overlay.Checks >= 2); // checked at plan and again at apply

        Assert.True(_w.Plan(Apply()).NoChange);
    }

    [Fact]
    public void Overlay_undo_restores_the_previous_version_then_removes_it()
    {
        var first = _w.Apply(Apply());
        var second = _w.Apply(Apply(File("package.psd1", "@{ Version = '2' }")));
        Assert.True(second.Ok, second.Message);
        Assert.Single(_w.Overlay.Packages[Pkg]);

        Assert.True(_w.Send(RequestAction.Undo, entry: second.EntryId).Ok);
        Assert.Equal(2, _w.Overlay.Packages[Pkg].Count);
        Assert.True(_w.Send(RequestAction.Undo, entry: first.EntryId).Ok);
        Assert.False(_w.Overlay.Packages.ContainsKey(Pkg));
        Assert.Empty(_w.RestorePoints.Created);
    }

    [Fact]
    public void Overlay_undo_refuses_when_the_package_changed_since()
    {
        var first = _w.Apply(Apply());
        _w.Overlay.Packages[Pkg] = [File("package.psd1", "edited by an administrator")];
        var r = _w.Send(RequestAction.Undo, entry: first.EntryId);
        Assert.Equal(ErrorCode.Conflict, r.Error);
    }

    [Fact]
    public void Overlay_remove_and_its_undo()
    {
        _w.Apply(Apply());
        var r = _w.Apply(new Operation(Op.OverlayRemove, Package: Pkg));
        Assert.True(r.Ok, r.Message);
        Assert.False(_w.Overlay.Packages.ContainsKey(Pkg));
        Assert.True(_w.Send(RequestAction.Undo, entry: r.EntryId).Ok);
        Assert.Equal(2, _w.Overlay.Packages[Pkg].Count);
        Assert.True(_w.Plan(new Operation(Op.OverlayRemove, Package: "Guilda.Local.Other")).NoChange);
    }

    [Fact]
    public void Overlay_apply_is_denied_when_the_checker_finds_problems()
    {
        _w.Overlay.Problems.Add("Guilda.Local.MyTools.psm1 line 1: forbidden-command: Set-MpPreference");
        var r = _w.Send(RequestAction.Plan, Apply());
        Assert.Equal(ErrorCode.Denied, r.Error);
        Assert.Contains("Set-MpPreference", r.Message, StringComparison.Ordinal);
        Assert.Empty(_w.Overlay.Packages);
    }

    [Fact]
    public void A_failed_write_is_journaled_as_failed_and_reported()
    {
        _w.Overlay.FailNextWrite = true;
        var r = _w.Apply(Apply());
        Assert.Equal(ErrorCode.Failed, r.Error);
        Assert.Equal("failed", Assert.Single(_w.Send(RequestAction.Journal).Entries!).Status);
    }

    public static TheoryData<string, Operation> BadOverlayOps => new()
    {
        { "bad name", Apply() with { Package = "Guilda.Local.x" } },
        { "path traversal", Apply(File("package.psd1", "x"), File("files/../evil.txt", "x")) },
        { "script under files", Apply(File("package.psd1", "x"), File("files/run.ps1", "x")) },
        { "another module", Apply(File("package.psd1", "x"), File("Guilda.Local.Other.psm1", "x")) },
        { "rooted path", Apply(File("package.psd1", "x"), File("/etc/passwd", "x")) },
        { "backslash path", Apply(File("package.psd1", "x"), File(@"files\a.txt", "x")) },
        { "duplicate", Apply(File("package.psd1", "x"), File("package.psd1", "x")) },
        { "case duplicate", Apply(File("package.psd1", "x"), File("files/A.txt", "x"), File("files/a.txt", "x")) },
        { "no package.psd1", Apply(File("README.md", "x")) },
        { "no files", Apply() with { Files = [] } },
        { "hash mismatch", Apply(new OverlayFile("package.psd1", new string('0', 64), Convert.ToBase64String([1]))) },
        { "uppercase hash", Apply(File("package.psd1", "x") with { Sha256 = File("package.psd1", "x").Sha256.ToUpperInvariant() }) },
        { "not base64", Apply(new OverlayFile("package.psd1", new string('0', 64), "%%%")) },
        { "too large", Apply(File("package.psd1", "x"), File("files/big.txt", new byte[LocalRules.MaxFileBytes + 1])) },
        { "too many", Apply([.. Enumerable.Range(0, 65).Select(i => File($"files/{i}.txt", "x")), File("package.psd1", "x")]) },
        { "bad version", Apply() with { Version = "v1" } },
        { "short commit", Apply() with { Commit = "abc1234" } },
        { "foreign field", Apply() with { Name = "Spooler" } },
        { "remove with files", new Operation(Op.OverlayRemove, Package: Pkg, Files: [File("package.psd1", "x")]) },
    };

    [Theory]
    [MemberData(nameof(BadOverlayOps))]
    public void Bad_overlay_operations_are_refused(string why, Operation op)
    {
        var r = _w.Send(RequestAction.Plan, op);
        Assert.False(r.Ok, why);
        Assert.Equal(ErrorCode.InvalidArgument, r.Error);
        Assert.Empty(_w.Overlay.Packages);
    }

    [Fact]
    public void Total_size_is_limited()
    {
        var big = new byte[LocalRules.MaxFileBytes];
        var r = _w.Send(RequestAction.Plan, Apply(File("package.psd1", "x"), File("files/a.png", big), File("files/b.png", big),
            File("files/c.png", big)));
        Assert.Equal(ErrorCode.InvalidArgument, r.Error);
        Assert.Contains("512 KiB", r.Message, StringComparison.Ordinal);
    }

    [Fact]
    public void Iso_rebuild_shows_the_iso_the_edition_and_the_packages_and_starts_one_job()
    {
        _w.Apply(Apply());
        var plan = _w.Plan(Rebuild(Pkg));
        Assert.False(plan.NoChange);
        Assert.Contains(plan.Changes, c => c.Target == "source ISO" && c.Before == @"D:\iso\Win11_26H2_Spanish_x64.iso");
        Assert.Contains(plan.Changes, c => c.Target == "edition" && c.After == "Windows 11 Pro");
        Assert.Contains(plan.Changes, c => c.Target == $"local package {Pkg}");
        Assert.Contains(plan.Changes, c => c.After.Contains("no autounattend", StringComparison.Ordinal));
        Assert.StartsWith("not reversible", plan.Undo, StringComparison.Ordinal);

        using var gate = new ManualResetEventSlim();
        using var entered = new ManualResetEventSlim();
        _w.BuildBody = (_, p) =>
        {
            p.Stage("building");
            entered.Set();
            p.Log("stage 01 verify");
            gate.Wait(TimeSpan.FromSeconds(10), TestContext.Current.CancellationToken);
            p.Output(@"C:\ProgramData\GuildaOS\builds\out\GuildaOS.iso");
        };
        var r = _w.Apply(Rebuild(Pkg));
        Assert.True(r.Ok, r.Message);
        Assert.True(entered.Wait(TimeSpan.FromSeconds(10), TestContext.Current.CancellationToken));
        var started = Assert.Single(_w.BuildsStarted);
        Assert.Equal([Pkg], started.Packages);
        Assert.Matches("^build-[0-9a-f]{8}$", started.Id);
        Assert.Empty(_w.RestorePoints.Created);

        var status = _w.Send(RequestAction.BuildStatus).Build!;
        Assert.Equal(BuildState.Running, status.State);
        Assert.Equal(ErrorCode.Conflict, _w.Send(RequestAction.Plan, Rebuild(Pkg)).Error); // one at a time

        gate.Set();
        Assert.True(_w.Builds.Wait(TimeSpan.FromSeconds(10)));
        status = _w.Send(RequestAction.BuildStatus).Build!;
        Assert.Equal(BuildState.Succeeded, status.State);
        Assert.Equal(@"C:\ProgramData\GuildaOS\builds\out\GuildaOS.iso", status.OutputIso);
        Assert.Contains("stage 01 verify", status.Log!);
        Assert.Equal(ErrorCode.Denied, _w.Send(RequestAction.Undo, entry: r.EntryId).Error);
    }

    [Fact]
    public void Iso_rebuild_can_be_cancelled_and_failures_are_reported()
    {
        _w.BuildBody = (_, p) => Task.Delay(TimeSpan.FromSeconds(10), p.Token).GetAwaiter().GetResult();
        Assert.True(_w.Apply(Rebuild()).Ok);
        var r = _w.Send(RequestAction.BuildCancel);
        Assert.True(r.Ok);
        Assert.True(_w.Builds.Wait(TimeSpan.FromSeconds(10)));
        Assert.Equal(BuildState.Cancelled, _w.Send(RequestAction.BuildStatus).Build!.State);
        Assert.Contains(System.IO.File.ReadAllLines(_w.AuditPath), l => l.Contains("build.cancel", StringComparison.Ordinal));

        _w.BuildBody = (_, _) => throw new InvalidOperationException("the ISO does not match any official hash");
        Assert.True(_w.Apply(Rebuild()).Ok);
        Assert.True(_w.Builds.Wait(TimeSpan.FromSeconds(10)));
        var status = _w.Send(RequestAction.BuildStatus).Build!;
        Assert.Equal(BuildState.Failed, status.State);
        Assert.Equal("the ISO does not match any official hash", status.Message);
        Assert.False(_w.Builds.Cancel());
    }

    public static TheoryData<string, Operation> BadRebuilds => new()
    {
        { "UNC path", Rebuild() with { SourceIso = @"\\server\share\win.iso" } },
        { "relative path", Rebuild() with { SourceIso = @"iso\win.iso" } },
        { "traversal", Rebuild() with { SourceIso = @"D:\iso\..\win.iso" } },
        { "not an iso", Rebuild() with { SourceIso = @"D:\iso\win.wim" } },
        { "device path", Rebuild() with { SourceIso = @"\\?\D:\iso\win.iso" } },
        { "stream", Rebuild() with { SourceIso = @"D:\iso\win.iso:evil.iso" } },
        { "bad edition", Rebuild() with { Edition = "Windows 11 Pro\" -UnattendUserName x" } },
        { "other os", Rebuild() with { Edition = "Windows Server 2025" } },
        { "bad package", Rebuild("Guilda.Provision") },
        { "duplicate package", Rebuild(Pkg, Pkg) },
        { "foreign field", Rebuild() with { Package = Pkg } },
    };

    [Theory]
    [MemberData(nameof(BadRebuilds))]
    public void Bad_rebuilds_are_refused(string why, Operation op)
    {
        _w.Apply(Apply());
        var r = _w.Send(RequestAction.Plan, op);
        Assert.False(r.Ok, why);
        Assert.Equal(ErrorCode.InvalidArgument, r.Error);
    }

    [Fact]
    public void Iso_rebuild_needs_the_packages_in_the_overlay()
    {
        var r = _w.Send(RequestAction.Plan, Rebuild(Pkg));
        Assert.Equal(ErrorCode.NotFound, r.Error);
        Assert.Contains("overlay.apply", r.Message, StringComparison.Ordinal);
    }

    [Fact]
    public void A_plan_is_bound_to_the_overlay_content_of_the_packages()
    {
        _w.Apply(Apply());
        var plan = _w.Plan(Rebuild(Pkg));
        _w.Overlay.Packages[Pkg] = [File("package.psd1", "changed")];
        var r = _w.Send(RequestAction.Apply, Rebuild(Pkg), plan.Hash);
        Assert.Equal(ErrorCode.Conflict, r.Error);
        Assert.Empty(_w.BuildsStarted);
    }

    [Fact]
    public void Services_without_the_w9_backends_refuse_clearly()
    {
        var engine = new Engine(_w.Backends with { Overlay = null, Builds = null }, _w.Dir);
        var r = engine.Handle(new Request(Protocol.Version, "r", RequestAction.Plan, Apply()), _w.Client);
        Assert.Equal(ErrorCode.Failed, r.Error);
        Assert.Contains("overlay", r.Message, StringComparison.Ordinal);
        r = engine.Handle(new Request(Protocol.Version, "r", RequestAction.BuildStatus), _w.Client);
        Assert.Equal(ErrorCode.Failed, r.Error);
    }

    [Theory]
    [InlineData("package.psd1", true)]
    [InlineData("README.md", true)]
    [InlineData("Guilda.Local.MyTools.psm1", true)]
    [InlineData("Guilda.Local.MyTools.psd1", true)]
    [InlineData("files/sub/logo.PNG", true)]
    [InlineData("files/a.ps1", false)]
    [InlineData("files/", false)]
    [InlineData("files//a.txt", false)]
    [InlineData("files/./a.txt", false)]
    [InlineData("readme.md", false)]
    [InlineData("package.psd1/", false)]
    public void The_file_allowlist_matches_the_other_checkers(string path, bool allowed) =>
        Assert.Equal(allowed, LocalRules.IsAllowedFile(Pkg, path));
}
