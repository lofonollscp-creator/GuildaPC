// SPDX-License-Identifier: GPL-3.0-or-later
// The fixed rules: what may be named, and what is never touched.

using Guilda.PrivSvc.Core;

namespace Guilda.PrivSvc.Tests;

public sealed class RulesTests
{
    [Theory]
    [InlineData(@"HKLM\SOFTWARE\Policies\BraveSoftware\Brave", @"SOFTWARE\Policies\BraveSoftware\Brave")]
    [InlineData(@"hklm\software\policies\Google\Chrome", @"software\policies\Google\Chrome")]
    [InlineData(@"HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Mozilla\Firefox", @"SOFTWARE\Policies\Mozilla\Firefox")]
    [InlineData(@"HKLM\SOFTWARE\Policies\Microsoft\Edge", @"SOFTWARE\Policies\Microsoft\Edge")]
    [InlineData(@"HKLM\SOFTWARE\Policies\Microsoft\Windows\Personalization", @"SOFTWARE\Policies\Microsoft\Windows\Personalization")]
    public void Policy_paths_are_accepted_as_written(string path, string subKey) =>
        Assert.Equal(subKey, Rules.ParseRegistryPath(path));

    [Theory]
    [InlineData(null)]
    [InlineData("")]
    [InlineData(@"HKCU\SOFTWARE\Policies\X")]
    [InlineData(@"HKLM")]
    [InlineData(@"HKLM\SOFTWARE\Policies\")]
    [InlineData(@"HKLM\SOFTWARE\\Policies\X")]
    [InlineData(@"HKLM\SOFTWARE\Policies\.\X")]
    [InlineData(@"HKLM\SOFTWARE\Policies\..\Microsoft\X")]
    [InlineData(@"HKLM\SOFTWARE\Policies\ X")]
    [InlineData(@"HKLM\SOFTWARE\Policies\X ")]
    [InlineData("HKLM\\SOFTWARE\\Policies\\X\0Y")]
    [InlineData("HKLM\\SOFTWARE\\Policies\\X\nY")]
    [InlineData(@"HKLM/SOFTWARE/Policies/X")]
    [InlineData(@"HKLM\SOFTWARE\Policies/X")]
    public void Malformed_paths_are_invalid(string? path) =>
        Assert.Equal(ErrorCode.InvalidArgument, Assert.Throws<PrivSvcException>(() => Rules.ParseRegistryPath(path)).Code);

    [Fact]
    public void Over_long_and_over_deep_paths_are_invalid()
    {
        var longSegment = @"HKLM\SOFTWARE\Policies\" + new string('a', 256);
        var deep = @"HKLM\SOFTWARE\Policies" + string.Concat(Enumerable.Repeat(@"\a", 31));
        var tooLong = @"HKLM\SOFTWARE\Policies\" + string.Join('\\', Enumerable.Repeat(new string('b', 100), 5));
        foreach (var p in new[] { longSegment, deep, tooLong })
        {
            Assert.Equal(ErrorCode.InvalidArgument, Assert.Throws<PrivSvcException>(() => Rules.ParseRegistryPath(p)).Code);
        }
    }

    [Theory]
    [InlineData(@"HKLM\SOFTWARE\Policies")]                                         // the root itself
    [InlineData(@"HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Run")]
    [InlineData(@"HKLM\SYSTEM\CurrentControlSet\Services\WinDefend")]
    [InlineData(@"HKLM\SAM\SAM")]
    [InlineData(@"HKLM\SECURITY\Policy")]
    [InlineData(@"HKLM\SOFTWARE\PoliciesX\Y")]
    [InlineData(@"HKLM\SOFTWARE\Policies\GuildaOS")]
    [InlineData(@"HKLM\SOFTWARE\Policies\guildaos\Assistant")]
    [InlineData(@"HKLM\SOFTWARE\Policies\Microsoft\Windows Defender")]
    [InlineData(@"HKLM\SOFTWARE\Policies\Microsoft\Windows Defender Security Center\Notifications")]
    [InlineData(@"HKLM\SOFTWARE\Policies\Microsoft\WindowsFirewall\DomainProfile")]
    [InlineData(@"HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU")]
    [InlineData(@"HKLM\SOFTWARE\Policies\Microsoft\FVE")]
    [InlineData(@"HKLM\SOFTWARE\Policies\Microsoft\Windows\System")]
    [InlineData(@"HKLM\SOFTWARE\Policies\Microsoft\Windows\Installer")]
    [InlineData(@"HKLM\SOFTWARE\Policies\Microsoft\Windows NT\Terminal Services")]
    [InlineData(@"HKLM\SOFTWARE\Policies\Microsoft\SystemCertificates\Root\Certificates")]
    [InlineData(@"HKLM\SOFTWARE\Policies\Microsoft\Windows\DeviceGuard")]
    public void Paths_outside_policies_or_on_the_deny_list_are_denied(string path) =>
        Assert.Equal(ErrorCode.Denied, Assert.Throws<PrivSvcException>(() => Rules.ParseRegistryPath(path)).Code);

    [Theory]
    [InlineData("HomepageLocation")]
    [InlineData("Some value with spaces")]
    public void Value_names(string name) => Assert.Equal(name, Rules.ParseValueName(name));

    [Theory]
    [InlineData(null, ErrorCode.InvalidArgument)]
    [InlineData("", ErrorCode.InvalidArgument)]
    [InlineData("a\0b", ErrorCode.InvalidArgument)]
    [InlineData("SmartScreenEnabled", ErrorCode.Denied)]
    [InlineData("smartscreenforTrustedDownloadsEnabled", ErrorCode.Denied)]
    [InlineData("DisableDefender", ErrorCode.Denied)]
    [InlineData("FirewallRules", ErrorCode.Denied)]
    public void Bad_value_names(string? name, ErrorCode code) =>
        Assert.Equal(code, Assert.Throws<PrivSvcException>(() => Rules.ParseValueName(name)).Code);

    [Fact]
    public void Over_long_value_name() =>
        Assert.Throws<PrivSvcException>(() => Rules.ParseValueName(new string('v', 256)));

    [Theory]
    [InlineData("Spooler", true)]
    [InlineData("MSSQL$SQLEXPRESS", false)]
    [InlineData("wlidsvc", true)]
    [InlineData("a_b-c.d", true)]
    [InlineData("-flag", false)]
    [InlineData("a b", false)]
    [InlineData("a\\b", false)]
    [InlineData("", false)]
    [InlineData(null, false)]
    public void Service_names(string? name, bool ok) => Assert.Equal(ok, Rules.IsValidServiceName(name));

    [Theory]
    [InlineData("VideoLAN.VLC", true)]
    [InlineData("Microsoft.VCRedist.2015+.x64", true)]
    [InlineData("Git.Git", true)]
    [InlineData("VLC", false)]
    [InlineData("--override", false)]
    [InlineData("A.B --silent", false)]
    [InlineData("A.B;calc", false)]
    [InlineData("A.", false)]
    [InlineData(null, false)]
    public void Package_ids(string? id, bool ok) => Assert.Equal(ok, Rules.IsValidPackageId(id));

    [Fact]
    public void Package_ids_have_a_length_limit() =>
        Assert.False(Rules.IsValidPackageId("A." + new string('b', 127)));

    [Theory]
    [InlineData("1.2.3", true)]
    [InlineData("2024.1-beta+5", true)]
    [InlineData("-1", false)]
    [InlineData("1 2", false)]
    [InlineData("1\"", false)]
    [InlineData(null, false)]
    public void Versions(string? v, bool ok) => Assert.Equal(ok, Rules.IsValidVersion(v));

    [Theory]
    [InlineData(null, "not stated")]
    [InlineData("  ", "not stated")]
    [InlineData("guilda chat", "guilda chat")]
    [InlineData("a\r\nfake line", "a  fake line")]
    public void Origins_are_single_line(string? origin, string expected) =>
        Assert.Equal(expected, Rules.SanitizeOrigin(origin));

    [Fact]
    public void Long_origins_are_cut()
    {
        var s = Rules.SanitizeOrigin(new string('o', 500));
        Assert.Equal(Rules.MaxOrigin + 1, s.Length);
        Assert.EndsWith("…", s, StringComparison.Ordinal);
    }

    [Theory]
    [InlineData(@"A\B", @"A", true)]
    [InlineData(@"a\b", @"A", true)]
    [InlineData(@"A", @"A", true)]
    [InlineData(@"AB", @"A", false)]
    [InlineData(@"A", @"A\B", false)]
    public void IsUnder_is_segment_wise(string path, string prefix, bool under) =>
        Assert.Equal(under, Rules.IsUnder(path, prefix));
}
