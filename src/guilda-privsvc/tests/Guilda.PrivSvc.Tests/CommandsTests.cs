// SPDX-License-Identifier: GPL-3.0-or-later
// The exact command lines the service runs, and reading the winget helper's result.

using Guilda.PrivSvc.Core;

namespace Guilda.PrivSvc.Tests;

public sealed class CommandsTests
{
    private const string Script = @"C:\Program Files\GuildaOS\privsvc\Invoke-GuildaWinget.ps1";

    [Fact]
    public void Helper_arguments_are_a_fixed_list()
    {
        Assert.Equal(
            ["-NoLogo", "-NoProfile", "-NonInteractive", "-File", Script, "-Action", "Install", "-Id", "Git.Git", "-Version", "2.52.0"],
            Commands.WingetHelper(Script, "Install", "Git.Git", "2.52.0"));
        Assert.Equal(["-NoLogo", "-NoProfile", "-NonInteractive", "-File", Script, "-Action", "Get", "-Id", "A.B"],
            Commands.WingetHelper(Script, "Get", "A.B", null));
    }

    [Theory]
    [InlineData("Install", "--override", null)]
    [InlineData("Install", "A.B -Force", null)]
    [InlineData("Install", "A", null)]
    [InlineData("Install", "A.B", "-1")]
    [InlineData("Uninstall", "A.B", "1.0")]
    [InlineData("Remove", "A.B", null)]
    public void Helper_refuses_anything_but_plain_values(string action, string id, string? version) =>
        Assert.Throws<PrivSvcException>(() => Commands.WingetHelper(Script, action, id, version));

    [Fact]
    public void Helper_needs_a_script() =>
        Assert.Throws<ArgumentNullException>(() => Commands.WingetHelper(null!, "Get", "A.B", null));

    [Fact]
    public void Helper_result_is_the_last_json_line()
    {
        var r = Commands.ParseWingetHelper("WARNING: something\r\n{\"ok\":true,\"installed_version\":\"2.52.0\",\"status\":\"Ok\",\"detail\":\"\"}\r\n");
        Assert.Equal(new WingetHelperResult(true, "2.52.0", "Ok", ""), r);
        Assert.Null(Commands.ParseWingetHelper("""{"ok":true,"installed_version":null,"status":"Ok","detail":""}""").InstalledVersion);
        Assert.Null(Commands.ParseWingetHelper("""{"ok":true,"installed_version":""}""").InstalledVersion);
        var failed = Commands.ParseWingetHelper("""{"ok":false,"status":"InstallError","detail":"installer exit 1603"}""");
        Assert.False(failed.Ok);
        Assert.Equal("InstallError", failed.Status);
    }

    [Theory]
    [InlineData("")]
    [InlineData("no json here")]
    [InlineData("{not json")]
    [InlineData("""{"status":"Ok"}""")]
    [InlineData("""{"ok":"yes"}""")]
    public void Helper_garbage_is_a_failure(string output) =>
        Assert.Equal(ErrorCode.Failed, Assert.Throws<PrivSvcException>(() => Commands.ParseWingetHelper(output)).Code);

    [Fact]
    public void Helper_parse_needs_output() =>
        Assert.Throws<ArgumentNullException>(() => Commands.ParseWingetHelper(null!));

    [Theory]
    [InlineData(StartType.Automatic, "auto")]
    [InlineData(StartType.AutomaticDelayed, "delayed-auto")]
    [InlineData(StartType.Manual, "demand")]
    [InlineData(StartType.Disabled, "disabled")]
    public void Sc_start_type(StartType type, string value) =>
        Assert.Equal(["config", "Spooler", "start=", value], Commands.ScConfigStart("Spooler", type));

    [Fact]
    public void Sc_refuses_bad_input()
    {
        Assert.Throws<PrivSvcException>(() => Commands.ScConfigStart("a b", StartType.Manual));
        Assert.Throws<PrivSvcException>(() => Commands.ScConfigStart("Spooler", (StartType)9));
    }
}
