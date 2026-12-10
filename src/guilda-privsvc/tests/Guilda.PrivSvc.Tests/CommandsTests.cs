// SPDX-License-Identifier: GPL-3.0-or-later
// The exact command lines the service runs, and reading winget's table.

using Guilda.PrivSvc.Core;

namespace Guilda.PrivSvc.Tests;

public sealed class CommandsTests
{
    [Fact]
    public void Install_arguments_are_exact_machine_wide_and_silent()
    {
        Assert.Equal(
            ["install", "--exact", "--id", "Git.Git", "--version", "2.52.0", "--scope", "machine", "--silent",
             "--accept-package-agreements", "--source", "winget", "--accept-source-agreements", "--disable-interactivity"],
            Commands.WingetInstall("Git.Git", "2.52.0"));
        Assert.DoesNotContain("--version", Commands.WingetInstall("Git.Git", null));
    }

    [Fact]
    public void List_and_uninstall_arguments()
    {
        Assert.Equal(["list", "--exact", "--id", "A.B", "--source", "winget", "--accept-source-agreements", "--disable-interactivity"],
            Commands.WingetList("A.B"));
        Assert.Equal(["uninstall", "--exact", "--id", "A.B", "--silent", "--all-versions", "--source", "winget",
            "--accept-source-agreements", "--disable-interactivity"], Commands.WingetUninstall("A.B"));
    }

    [Theory]
    [InlineData("--override")]
    [InlineData("A.B --override x")]
    [InlineData("A")]
    public void Arguments_refuse_anything_but_an_id(string id)
    {
        Assert.Throws<PrivSvcException>(() => Commands.WingetInstall(id, null));
        Assert.Throws<PrivSvcException>(() => Commands.WingetList(id));
        Assert.Throws<PrivSvcException>(() => Commands.WingetUninstall(id));
    }

    [Fact]
    public void Install_refuses_a_bad_version() =>
        Assert.Throws<PrivSvcException>(() => Commands.WingetInstall("A.B", "--force"));

    [Fact]
    public void Installed_version_is_read_whatever_the_language_of_the_headers()
    {
        const string english = "\r   - \r   \\ \r\nName  Id       Version Available Source\r\n-----------------------------------\r\nGit   Git.Git  2.52.0  2.53.0    winget\r\n";
        const string spanish = "Nombre                    Id            Versión   Origen\n----------------------------------------\nMicrosoft Visual C++ 2015 Microsoft.VCRedist.2015+.x64 14.44.35211.0 winget\n";
        Assert.Equal("2.52.0", Commands.ParseInstalledVersion(english, "git.git"));
        Assert.Equal("14.44.35211.0", Commands.ParseInstalledVersion(spanish, "Microsoft.VCRedist.2015+.x64"));
        Assert.Equal("< 3.0", Commands.ParseInstalledVersion("Tool  A.B  < 3.0  winget", "A.B"));
        Assert.Null(Commands.ParseInstalledVersion("No installed package found matching input criteria.", "A.B"));
        Assert.Null(Commands.ParseInstalledVersion("A.B", "A.B"));
        Assert.Null(Commands.ParseInstalledVersion("", "A.B"));
        Assert.Throws<ArgumentNullException>(() => Commands.ParseInstalledVersion(null!, "A.B"));
    }

    [Fact]
    public void Exit_codes_are_explained()
    {
        Assert.Contains("no installed package", Commands.DescribeWingetExit(Commands.WingetNoApplicationsFound), StringComparison.Ordinal);
        Assert.Equal("winget failed with exit code 0x00000005", Commands.DescribeWingetExit(5));
    }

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
