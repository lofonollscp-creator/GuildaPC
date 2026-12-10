// SPDX-License-Identifier: GPL-3.0-or-later
// The Windows facilities the engine uses. The service implements them with the real APIs; tests use fakes.

using System.Globalization;

namespace Guilda.PrivSvc.Core;

public enum ServiceState
{
    Stopped,
    Running,
    Other,
}

public sealed record ServiceInfo(string Name, string DisplayName, bool IsDriver, ServiceState State, StartType StartType);

public interface IServiceBackend
{
    /// <summary>The service, or null when there is none with that name.</summary>
    ServiceInfo? Find(string name);

    /// <summary>Start and wait until it runs (or throw).</summary>
    void StartService(string name);

    /// <summary>Stop and wait until it stops (or throw).</summary>
    void StopService(string name);

    void SetStartType(string name, StartType startType);
}

/// <summary>A registry value, compared and shown in a canonical text form.</summary>
public sealed record RegValue(RegistryValueKind Kind, string? Text = null, ulong? Number = null, IReadOnlyList<string>? Lines = null)
{
    public string Display => Kind switch
    {
        RegistryValueKind.Dword or RegistryValueKind.Qword =>
            $"{Kind.ToString().ToUpperInvariant()} {Number?.ToString(CultureInfo.InvariantCulture)}",
        RegistryValueKind.MultiString => $"MULTI_SZ [{string.Join(", ", (Lines ?? []).Select(l => $"\"{l}\""))}]",
        RegistryValueKind.ExpandString => $"EXPAND_SZ \"{Text}\"",
        _ => $"SZ \"{Text}\"",
    };

    public bool SameAs(RegValue? other) => other is not null && Display == other.Display;
}

public interface IRegistryBackend
{
    /// <summary>The value under HKLM\<paramref name="subKey"/>, or null when the key or value is missing.</summary>
    RegValue? ReadValue(string subKey, string valueName);

    bool KeyExists(string subKey);

    /// <summary>
    /// True when the key or one of its ancestors is a registry symbolic link. Writes never go through links:
    /// a link could point outside the allowed area.
    /// </summary>
    bool IsLinkOnPath(string subKey);

    /// <summary>Create the key (and missing parents) if needed and write the value.</summary>
    void WriteValue(string subKey, string valueName, RegValue value);

    /// <summary>Delete the value; no error when it is already gone.</summary>
    void DeleteValue(string subKey, string valueName);

    /// <summary>Delete the key if it has no values and no sub-keys; returns whether it was deleted.</summary>
    bool DeleteKeyIfEmpty(string subKey);
}

public sealed record InstalledPackage(string Id, string Version);

public interface IWingetBackend
{
    InstalledPackage? GetInstalled(string packageId);

    /// <summary>Install from the winget source, machine scope, silently; throw on failure.</summary>
    void Install(string packageId, string? version);

    void Uninstall(string packageId);
}

public enum RestorePointOutcome
{
    Created,
    AlreadyToday,
    Unavailable,
}

public sealed record RestorePointResult(RestorePointOutcome Outcome, string Detail);

public interface IRestorePoints
{
    /// <summary>Create a System Restore point; return Unavailable (with the reason) when Windows cannot.</summary>
    RestorePointResult Create(string description);
}

/// <summary>Who is calling: established by the pipe server from the client's token, never from the request.</summary>
public sealed record ClientInfo(string Sid, string User, int SessionId);

public interface IConsent
{
    /// <summary>
    /// Ask the user at the console of <paramref name="client"/>'s session, outside the assistant's process,
    /// and return true only on an explicit yes (timeout and errors are a no).
    /// </summary>
    bool Ask(ClientInfo client, string title, string text);
}

public interface IClock
{
    DateTimeOffset Now { get; }
}

public sealed class SystemClock : IClock
{
    public DateTimeOffset Now => DateTimeOffset.UtcNow;
}

/// <summary>
/// The machine overlay (W9, ADR-0018): %ProgramData%\GuildaOS\overlay\packages, admin-only, written only by
/// the service. Each package is a folder of files exactly as the user's repository holds them.
/// </summary>
public interface IOverlayBackend
{
    /// <summary>The package's files (sorted by path), or null when it is not in the overlay.</summary>
    IReadOnlyList<OverlayFile>? Read(string package);

    /// <summary>Replace the package with exactly these files (all at once: a failure leaves the old one).</summary>
    void Write(string package, IReadOnlyList<OverlayFile> files);

    /// <summary>Delete the package; no error when it is already gone.</summary>
    void Remove(string package);

    /// <summary>Names of the packages in the overlay.</summary>
    IReadOnlyList<string> List();

    /// <summary>
    /// The content checks of Test-GuildaLocalPackage (settings, forbidden code; the package is only parsed,
    /// never run). Returns the problems; empty means valid.
    /// </summary>
    IReadOnlyList<string> Check(string package, IReadOnlyList<OverlayFile> files);
}

/// <summary>What iso.rebuild asks the builder for. Output folder, work folder and options are the service's.</summary>
public sealed record BuildRequest(string Id, string SourceIso, string Edition, IReadOnlyList<string> Packages);

public interface IBuildBackend
{
    BuildStatus Status();

    /// <summary>Start the build in the background; throws Conflict when one is already running.</summary>
    void Start(BuildRequest request, string summary);

    /// <summary>Ask the running build to stop; false when none is running.</summary>
    bool Cancel();
}

public sealed record Backends(
    IServiceBackend Services,
    IRegistryBackend Registry,
    IWingetBackend Winget,
    IRestorePoints RestorePoints,
    IConsent Consent,
    IClock Clock,
    IOverlayBackend? Overlay = null,
    IBuildBackend? Builds = null)
{
    public IOverlayBackend RequireOverlay() =>
        Overlay ?? throw new PrivSvcException(ErrorCode.Failed, "the overlay is not available in this service");

    public IBuildBackend RequireBuilds() =>
        Builds ?? throw new PrivSvcException(ErrorCode.Failed, "ISO builds are not available in this service");
}
