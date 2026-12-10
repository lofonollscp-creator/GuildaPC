// SPDX-License-Identifier: GPL-3.0-or-later
// W9 command lines (package checker, builder), the checker's report, and the build job's edge cases.

using Guilda.PrivSvc.Core;

namespace Guilda.PrivSvc.Tests;

public sealed class W9CommandsTests
{
    private const string Checker = @"C:\Program Files\GuildaOS\provisioning\local\Test-GuildaLocalPackage.ps1";
    private const string BuilderScript = @"C:\Program Files\GuildaOS\builder\New-GuildaIso.ps1";

    [Fact]
    public void Checker_arguments_are_fixed()
    {
        Assert.Equal(
            ["-NoLogo", "-NoProfile", "-NonInteractive", "-File", Checker, "-Path", "C:/x/Guilda.Local.MyTools", "-Analyzer", "IfAvailable", "-Json"],
            Commands.PackageChecker(Checker, "C:/x/Guilda.Local.MyTools"));
        Assert.Throws<PrivSvcException>(() => Commands.PackageChecker(Checker, "C:/x/-Analyzer"));
    }

    [Theory]
    [InlineData("noise\n{\"Name\":\"Guilda.Local.A\",\"Ok\":true,\"Problems\":[]}\n", 0)]
    [InlineData("{\"Ok\":false,\"Problems\":[\"a\",\"b\"]}", 2)]
    [InlineData("{\"Ok\":false}", 1)]
    [InlineData("{\"Ok\":\"yes\",\"Problems\":[]}", 1)]
    [InlineData("WARNING: no JSON at all", 1)]
    [InlineData("{not json", 1)]
    public void Checker_reports_are_read_strictly(string output, int problems) =>
        Assert.Equal(problems, Commands.ParsePackageChecker(output).Count);

    [Fact]
    public void Builder_arguments_never_ask_for_an_unattend_user()
    {
        var args = Commands.Builder(BuilderScript, @"C:\w\b\source.iso", "Windows 11 Pro", "build-1a2b3c4d", @"C:\w", @"C:\o", @"C:\w\b\local");
        Assert.Equal(
            ["-NoLogo", "-NoProfile", "-NonInteractive", "-File", BuilderScript, "-IsoPath", @"C:\w\b\source.iso", "-ImageName", "Windows 11 Pro",
             "-FirstLogonProfile", "", "-BuildId", "build-1a2b3c4d", "-WorkRoot", @"C:\w", "-OutputDirectory", @"C:\o",
             "-LocalPackagesPath", @"C:\w\b\local"],
            args);
        Assert.DoesNotContain("-UnattendUserName", args);
        Assert.DoesNotContain("-ExpectedSha256", args);
        Assert.DoesNotContain("-LocalPackagesPath", Commands.Builder(BuilderScript, "i", "Windows 11 Pro", "b", "w", "o", null));
        Assert.Throws<PrivSvcException>(() => Commands.Builder(BuilderScript, "i", "Windows 11 Pro -X", "b", "w", "o", null));
        Assert.Throws<PrivSvcException>(() => Commands.Builder(BuilderScript, "i", "Windows 11 Pro", "b c", "w", "o", null));
    }

    [Theory]
    [InlineData(@"D:\iso\Win11_26H2_Spanish_x64.iso", true)]
    [InlineData(@"C:\Users\ana\Downloads\Win11 (1).ISO", true)]
    [InlineData(@"D:\iso\win.iso.", false)]
    [InlineData(@"D:\iso.\win.iso", false)]
    [InlineData(@"D:\iso\ \win.iso", false)]
    [InlineData(null, false)]
    public void Iso_paths(string? path, bool ok) => Assert.Equal(ok, LocalRules.IsValidIsoPath(path));

    [Theory]
    [InlineData("Windows 11 Pro", true)]
    [InlineData("Windows 11 Pro for Workstations", true)]
    [InlineData("Windows 11  Pro", false)]
    [InlineData("Windows 10 Pro", false)]
    [InlineData(null, false)]
    public void Editions(string? edition, bool ok) => Assert.Equal(ok, LocalRules.IsValidEdition(edition));

    [Fact]
    public void Too_many_build_packages_are_refused()
    {
        using var w = new World();
        var op = new Operation(Op.IsoRebuild, SourceIso: @"D:\a.iso", Edition: "Windows 11 Pro",
            Packages: [.. Enumerable.Range(0, LocalRules.MaxBuildPackages + 1).Select(i => $"Guilda.Local.P{i}")]);
        Assert.Equal(ErrorCode.InvalidArgument, w.Send(RequestAction.Plan, op).Error);
    }

    [Fact]
    public void A_long_overlay_change_list_is_shortened_in_the_dialog()
    {
        using var w = new World();
        var files = Enumerable.Range(0, 30).Select(i => new OverlayFile($"files/{i:00}.txt", Sha("x"), "eA==")).ToList();
        files.Add(new OverlayFile("package.psd1", Sha("x"), "eA=="));
        var r = w.Apply(new Operation(Op.OverlayApply, Package: "Guilda.Local.MyTools", Files: files));
        Assert.True(r.Ok, r.Message);
        Assert.Contains("… and 6 more", Assert.Single(w.Consent.Asked).Text, StringComparison.Ordinal);
    }

    private static string Sha(string text) =>
        Convert.ToHexStringLower(System.Security.Cryptography.SHA256.HashData(System.Text.Encoding.UTF8.GetBytes(text)));

    [Fact]
    public void Build_jobs_keep_a_short_log_and_refuse_a_second_start()
    {
        var clock = new FakeClock();
        using var entered = new ManualResetEventSlim();
        using var gate = new ManualResetEventSlim();
        using var jobs = new BuildJobs((_, p) =>
        {
            for (var i = 0; i < BuildJobs.LogLines + 10; i++)
            {
                p.Log($"line {i}");
            }
            p.Log(new string('x', 1000));
            entered.Set();
            gate.Wait(TimeSpan.FromSeconds(10), TestContext.Current.CancellationToken);
        }, clock);
        Assert.Equal(BuildState.Idle, jobs.Status().State);
        Assert.True(jobs.Wait(TimeSpan.Zero));
        Assert.Throws<ArgumentNullException>(() => jobs.Start(null!, "x"));
        jobs.Start(new BuildRequest("b1", "i", "Windows 11 Pro", []), "build");
        Assert.True(entered.Wait(TimeSpan.FromSeconds(10), TestContext.Current.CancellationToken));
        var ex = Assert.Throws<PrivSvcException>(() => jobs.Start(new BuildRequest("b2", "i", "Windows 11 Pro", []), "again"));
        Assert.Equal(ErrorCode.Conflict, ex.Code);
        var log = jobs.Status().Log!;
        Assert.Equal(BuildJobs.LogLines, log.Count);
        Assert.EndsWith("…", log[^1], StringComparison.Ordinal);
        gate.Set();
        Assert.True(jobs.Wait(TimeSpan.FromSeconds(10)));
        Assert.Equal(clock.Now, jobs.Status().FinishedAt);
        Assert.Throws<ArgumentNullException>(() => new BuildJobs(null!, clock));
        Assert.Throws<ArgumentNullException>(() => new BuildJobs((_, _) => { }, null!));
    }

    [Fact]
    public void A_job_that_fails_while_cancelling_counts_as_cancelled()
    {
        using var entered = new ManualResetEventSlim();
        using var jobs = new BuildJobs((_, p) =>
        {
            entered.Set();
            p.Token.WaitHandle.WaitOne(TimeSpan.FromSeconds(10));
            throw new InvalidOperationException("killed");
        }, new FakeClock());
        jobs.Start(new BuildRequest("b1", "i", "Windows 11 Pro", []), "build");
        Assert.True(entered.Wait(TimeSpan.FromSeconds(10), TestContext.Current.CancellationToken));
        Assert.True(jobs.Cancel());
        Assert.True(jobs.Wait(TimeSpan.FromSeconds(10)));
        Assert.Equal(BuildState.Cancelled, jobs.Status().State);
    }
}
