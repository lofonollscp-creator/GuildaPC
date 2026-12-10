// SPDX-License-Identifier: GPL-3.0-or-later
// What GuildaPrivSvc refuses, whatever the caller asks (spec 3.5, 8.4 "never" list, 10.3, 10.5).
//
// These lists are compiled into the signed service binary on purpose: they live in the admin-only install
// directory, so neither the assistant nor any user process can relax them (spec 8.5).

using System.Text.RegularExpressions;

namespace Guilda.PrivSvc.Core;

public static partial class Rules
{
    /// <summary>
    /// Services that keep Windows protected, updatable, licensed or running, plus GuildaPrivSvc itself. They
    /// may be started, never stopped or reconfigured.
    /// </summary>
    public static readonly IReadOnlySet<string> ProtectedServices = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
    {
        // Defender, Security Center, SmartScreen
        "WinDefend", "WdNisSvc", "Sense", "SecurityHealthService", "wscsvc", "SgrmBroker", "webthreatdefsvc",
        "webthreatdefusersvc", "MDCoreSvc",
        // Firewall and network filtering
        "mpssvc", "BFE",
        // Windows Update and servicing
        "wuauserv", "UsoSvc", "WaaSMedicSvc", "BITS", "DoSvc", "TrustedInstaller", "msiserver",
        // BitLocker, AppLocker / WDAC, credentials, certificates
        "BDESVC", "AppIDSvc", "SamSs", "KeyIso", "VaultSvc", "CryptSvc", "Netlogon",
        // Licensing and activation (no activation tricks, ever)
        "sppsvc", "ClipSVC", "LicenseManager",
        // Core of the OS
        "EventLog", "RpcSs", "RpcEptMapper", "DcomLaunch", "LSM", "Schedule", "Winmgmt", "gpsvc", "ProfSvc",
        "Power", "PlugPlay", "BrokerInfrastructure", "SystemEventsBroker", "CoreMessagingRegistrar",
        "AppXSvc", "StateRepository", "Appinfo", "Dhcp", "Dnscache", "nsi", "Audiosrv", "Themes",
        // GuildaOS itself
        "GuildaPrivSvc",
    };

    /// <summary>The only registry area the service writes to: machine policies (HKLM).</summary>
    public const string RegistryRoot = @"SOFTWARE\Policies";

    /// <summary>Policy subtrees that guard Windows' protections or would let a user become administrator.</summary>
    public static readonly IReadOnlyList<string> DeniedRegistryPrefixes =
    [
        @"SOFTWARE\Policies\GuildaOS",                                   // the assistant's own policy
        @"SOFTWARE\Policies\Microsoft\Windows Defender",                 // also "...Security Center"
        @"SOFTWARE\Policies\Microsoft\Microsoft Antimalware",
        @"SOFTWARE\Policies\Microsoft\MRT",
        @"SOFTWARE\Policies\Microsoft\WindowsFirewall",
        @"SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate",
        @"SOFTWARE\Policies\Microsoft\WindowsStore",
        @"SOFTWARE\Policies\Microsoft\Windows\DeviceGuard",
        @"SOFTWARE\Policies\Microsoft\FVE",                               // BitLocker
        @"SOFTWARE\Policies\Microsoft\Windows\System",                   // SmartScreen, logon, scripts
        @"SOFTWARE\Policies\Microsoft\Windows\SrpV2",                    // AppLocker
        @"SOFTWARE\Policies\Microsoft\Windows\Safer",
        @"SOFTWARE\Policies\Microsoft\Windows\Installer",                // AlwaysInstallElevated
        @"SOFTWARE\Policies\Microsoft\Windows\PowerShell",               // logging and execution policy
        @"SOFTWARE\Policies\Microsoft\Windows\EventLog",
        @"SOFTWARE\Policies\Microsoft\Windows\CredentialsDelegation",
        @"SOFTWARE\Policies\Microsoft\Windows\LanmanWorkstation",        // insecure guest logons
        @"SOFTWARE\Policies\Microsoft\Windows\LanmanServer",
        @"SOFTWARE\Policies\Microsoft\Windows NT\Terminal Services",     // remote desktop
        @"SOFTWARE\Policies\Microsoft\Windows NT\Printers",              // point-and-print elevation
        @"SOFTWARE\Policies\Microsoft\Cryptography",
        @"SOFTWARE\Policies\Microsoft\SystemCertificates",               // trusted roots
        @"SOFTWARE\Policies\Microsoft\Windows\WinRM",
        @"SOFTWARE\Policies\Microsoft\Windows\Windows Error Reporting",
        @"SOFTWARE\Policies\Microsoft\Windows\DataCollection",
    ];

    /// <summary>Value names refused anywhere, e.g. the SmartScreen switches of every browser policy.</summary>
    public static readonly IReadOnlyList<string> DeniedValueNameFragments = ["SmartScreen", "Defender", "Firewall"];

    /// <summary>Packages GuildaOS depends on or that must never be removed (CLAUDE.md hard rules).</summary>
    public static readonly IReadOnlySet<string> ProtectedPackages = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
    {
        "Microsoft.AppInstaller", "Microsoft.EdgeWebView2Runtime", "Microsoft.Edge", "Microsoft.PowerShell",
        "Microsoft.WindowsTerminal", "Microsoft.VCRedist.2015+.x64", "Microsoft.DotNet.DesktopRuntime.10",
        "Microsoft.DotNet.Runtime.10",
    };

    public const int MaxRegistryPath = 512;
    public const int MaxRegistrySegment = 255;
    public const int MaxRegistryDepth = 32;
    public const int MaxValueName = 255;
    public const int MaxStringData = 4096;
    public const int MaxLines = 64;
    public const int MaxLineLength = 1024;
    public const int MaxOrigin = 300;

    [GeneratedRegex(@"^[A-Za-z0-9][A-Za-z0-9_.\-]{0,79}$", RegexOptions.CultureInvariant)]
    private static partial Regex ServiceNamePattern();

    // winget ids are Publisher.Package[.More]; only the winget source is used.
    [GeneratedRegex(@"^[A-Za-z0-9][A-Za-z0-9_\-+]*(\.[A-Za-z0-9_\-+]+)+$", RegexOptions.CultureInvariant)]
    private static partial Regex PackageIdPattern();

    [GeneratedRegex(@"^[0-9A-Za-z][0-9A-Za-z.\-+_]{0,63}$", RegexOptions.CultureInvariant)]
    private static partial Regex VersionPattern();

    public static bool IsValidServiceName(string? name) => name is not null && ServiceNamePattern().IsMatch(name);

    public static bool IsValidPackageId(string? id) => id is not null && id.Length <= 128 && PackageIdPattern().IsMatch(id);

    public static bool IsValidVersion(string? version) => version is not null && VersionPattern().IsMatch(version);

    public static bool HasControlChars(string value) => value.Any(char.IsControl);

    /// <summary>
    /// Canonical HKLM sub-key (without the hive) for a path such as <c>HKLM\SOFTWARE\Policies\Brave</c>, or an
    /// exception. Forward slashes, empty, "." and ".." segments, control characters and over-long paths are
    /// refused rather than normalised, so what is shown to the user is exactly what is written.
    /// </summary>
    public static string ParseRegistryPath(string? path)
    {
        if (string.IsNullOrEmpty(path))
        {
            throw Invalid("path is required");
        }
        if (path.Length > MaxRegistryPath || HasControlChars(path) || path.Contains('/', StringComparison.Ordinal))
        {
            throw Invalid("path has forbidden characters or is too long");
        }
        string rest;
        if (path.StartsWith(@"HKLM\", StringComparison.OrdinalIgnoreCase))
        {
            rest = path[5..];
        }
        else if (path.StartsWith(@"HKEY_LOCAL_MACHINE\", StringComparison.OrdinalIgnoreCase))
        {
            rest = path[19..];
        }
        else
        {
            throw Invalid(@"path must start with HKLM\");
        }
        var segments = rest.Split('\\');
        if (segments.Length > MaxRegistryDepth)
        {
            throw Invalid("path is too deep");
        }
        foreach (var segment in segments)
        {
            if (segment.Length == 0 || segment is "." or ".." || segment.Length > MaxRegistrySegment
                || segment.Trim().Length != segment.Length)
            {
                throw Invalid($"path segment '{segment}' is not allowed");
            }
        }
        var subKey = string.Join('\\', segments);
        if (!IsUnder(subKey, RegistryRoot) || subKey.Length == RegistryRoot.Length)
        {
            throw new PrivSvcException(ErrorCode.Denied, $@"only keys under HKLM\{RegistryRoot}\ may be changed");
        }
        foreach (var denied in DeniedRegistryPrefixes)
        {
            if (IsUnder(subKey, denied) || subKey.StartsWith(denied, StringComparison.OrdinalIgnoreCase))
            {
                throw new PrivSvcException(ErrorCode.Denied, $@"HKLM\{denied} is protected: GuildaOS never changes it");
            }
        }
        return subKey;
    }

    public static string ParseValueName(string? name)
    {
        if (string.IsNullOrEmpty(name))
        {
            throw Invalid("value_name is required (the default value is not supported)");
        }
        if (name.Length > MaxValueName || HasControlChars(name))
        {
            throw Invalid("value_name has forbidden characters or is too long");
        }
        foreach (var fragment in DeniedValueNameFragments)
        {
            if (name.Contains(fragment, StringComparison.OrdinalIgnoreCase))
            {
                throw new PrivSvcException(ErrorCode.Denied, $"values about {fragment} are protected: GuildaOS never changes them");
            }
        }
        return name;
    }

    /// <summary><paramref name="path"/> equals <paramref name="prefix"/> or is below it (segment-wise).</summary>
    public static bool IsUnder(string path, string prefix) =>
        path.Equals(prefix, StringComparison.OrdinalIgnoreCase)
        || (path.Length > prefix.Length && path[prefix.Length] == '\\'
            && path.StartsWith(prefix, StringComparison.OrdinalIgnoreCase));

    public static string SanitizeOrigin(string? origin)
    {
        if (string.IsNullOrWhiteSpace(origin))
        {
            return "not stated";
        }
        var clean = new string([.. origin.Select(c => char.IsControl(c) ? ' ' : c)]).Trim();
        return clean.Length <= MaxOrigin ? clean : clean[..MaxOrigin] + "…";
    }

    private static PrivSvcException Invalid(string message) => new(ErrorCode.InvalidArgument, message);
}
