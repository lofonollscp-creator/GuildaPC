// SPDX-License-Identifier: GPL-3.0-or-later
// In-memory stand-ins for the Windows backends.

using Guilda.PrivSvc.Core;

namespace Guilda.PrivSvc.Tests;

internal sealed class FakeServices : IServiceBackend
{
    public Dictionary<string, ServiceInfo> All { get; } = new(StringComparer.OrdinalIgnoreCase);
    public bool FailNext { get; set; }
    public bool IgnoreNext { get; set; }

    public void Add(string name, ServiceState state = ServiceState.Stopped, StartType start = StartType.Manual, bool driver = false) =>
        All[name] = new ServiceInfo(name, $"{name} display", driver, state, start);

    public ServiceInfo? Find(string name) => All.GetValueOrDefault(name);

    public void StartService(string name) => Change(name, s => s with { State = ServiceState.Running });

    public void StopService(string name) => Change(name, s => s with { State = ServiceState.Stopped });

    public void SetStartType(string name, StartType startType) => Change(name, s => s with { StartType = startType });

    private void Change(string name, Func<ServiceInfo, ServiceInfo> f)
    {
        if (FailNext)
        {
            FailNext = false;
            throw new InvalidOperationException("access denied by the fake");
        }
        if (IgnoreNext)
        {
            IgnoreNext = false;
            return;
        }
        All[name] = f(All[name]);
    }
}

internal sealed class FakeRegistry : IRegistryBackend
{
    public Dictionary<string, Dictionary<string, RegValue>> Keys { get; } = new(StringComparer.OrdinalIgnoreCase);
    public HashSet<string> Links { get; } = new(StringComparer.OrdinalIgnoreCase);

    public FakeRegistry()
    {
        Keys[@"SOFTWARE"] = [];
        Keys[@"SOFTWARE\Policies"] = [];
    }

    public RegValue? ReadValue(string subKey, string valueName) =>
        Keys.TryGetValue(subKey, out var values) ? values.GetValueOrDefault(valueName) : null;

    public bool KeyExists(string subKey) => Keys.ContainsKey(subKey);

    public bool IsLinkOnPath(string subKey) => Links.Any(l => Rules.IsUnder(subKey, l));

    public void WriteValue(string subKey, string valueName, RegValue value)
    {
        var parts = subKey.Split('\\');
        for (var i = 1; i <= parts.Length; i++)
        {
            var path = string.Join('\\', parts[..i]);
            if (!Keys.ContainsKey(path))
            {
                Keys[path] = new(StringComparer.OrdinalIgnoreCase);
            }
        }
        Keys[subKey][valueName] = value;
    }

    public void DeleteValue(string subKey, string valueName)
    {
        if (Keys.TryGetValue(subKey, out var values))
        {
            values.Remove(valueName);
        }
    }

    public bool DeleteKeyIfEmpty(string subKey)
    {
        if (!Keys.TryGetValue(subKey, out var values) || values.Count > 0
            || Keys.Keys.Any(k => k.Length > subKey.Length && Rules.IsUnder(k, subKey)))
        {
            return false;
        }
        return Keys.Remove(subKey);
    }
}

internal sealed class FakeWinget : IWingetBackend
{
    public Dictionary<string, string> Installed { get; } = new(StringComparer.OrdinalIgnoreCase);
    public List<string> Calls { get; } = [];

    public InstalledPackage? GetInstalled(string packageId) =>
        Installed.TryGetValue(packageId, out var v) ? new InstalledPackage(packageId, v) : null;

    public void Install(string packageId, string? version)
    {
        Calls.Add($"install {packageId} {version}");
        Installed[packageId] = version ?? "9.9.9";
    }

    public void Uninstall(string packageId)
    {
        Calls.Add($"uninstall {packageId}");
        Installed.Remove(packageId);
    }
}

internal sealed class FakeRestorePoints : IRestorePoints
{
    public RestorePointOutcome Outcome { get; set; } = RestorePointOutcome.Created;
    public List<string> Created { get; } = [];

    public RestorePointResult Create(string description)
    {
        Created.Add(description);
        return new RestorePointResult(Outcome, Outcome == RestorePointOutcome.Unavailable ? "System Restore is off on C:" : "ok");
    }
}

internal sealed class FakeConsent : IConsent
{
    public bool Answer { get; set; } = true;
    public List<(ClientInfo Client, string Title, string Text)> Asked { get; } = [];

    public bool Ask(ClientInfo client, string title, string text)
    {
        Asked.Add((client, title, text));
        return Answer;
    }
}

internal sealed class FakeClock : IClock
{
    public DateTimeOffset Now { get; set; } = new(2026, 12, 10, 9, 0, 0, TimeSpan.Zero);
}

internal sealed class FakeOverlay : IOverlayBackend
{
    public Dictionary<string, IReadOnlyList<OverlayFile>> Packages { get; } = new(StringComparer.Ordinal);
    public List<string> Problems { get; } = [];
    public int Checks { get; private set; }
    public bool FailNextWrite { get; set; }

    public IReadOnlyList<OverlayFile>? Read(string package) => Packages.GetValueOrDefault(package);

    public void Write(string package, IReadOnlyList<OverlayFile> files)
    {
        if (FailNextWrite)
        {
            FailNextWrite = false;
            throw new IOException("disk full (fake)");
        }
        Packages[package] = [.. files];
    }

    public void Remove(string package) => Packages.Remove(package);

    public IReadOnlyList<string> List() => [.. Packages.Keys.Order(StringComparer.Ordinal)];

    public IReadOnlyList<string> Check(string package, IReadOnlyList<OverlayFile> files)
    {
        Checks++;
        return [.. Problems];
    }
}

internal sealed class World : IDisposable
{
    public FakeServices Services { get; } = new();
    public FakeRegistry Registry { get; } = new();
    public FakeWinget Winget { get; } = new();
    public FakeRestorePoints RestorePoints { get; } = new();
    public FakeConsent Consent { get; } = new();
    public FakeClock Clock { get; } = new();
    public FakeOverlay Overlay { get; } = new();
    public List<BuildRequest> BuildsStarted { get; } = [];
    public Action<BuildRequest, BuildProgress> BuildBody { get; set; } = (_, _) => { };
    public BuildJobs Builds { get; }
    public string Dir { get; } = Path.Combine(Path.GetTempPath(), "guilda-privsvc-" + Guid.NewGuid().ToString("N"));
    public ClientInfo Client { get; } = new("S-1-5-21-1-2-3-1001", @"PC\ana", 1);
    public Backends Backends { get; }
    public Engine Engine { get; private set; }

    public World()
    {
        Builds = new BuildJobs((r, p) => { BuildsStarted.Add(r); BuildBody(r, p); }, Clock);
        Backends = new Backends(Services, Registry, Winget, RestorePoints, Consent, Clock, Overlay, Builds);
        Engine = new Engine(Backends, Dir);
    }

    /// <summary>A new engine on the same data directory, as after a service restart.</summary>
    public void Restart() => Engine = new Engine(Backends, Dir);

    public string AuditPath => Path.Combine(Dir, "audit.jsonl");

    public Response Send(RequestAction action, Operation? op = null, string? hash = null, string? entry = null) =>
        Engine.Handle(new Request(Protocol.Version, "r1", action, op, hash, entry, "guilda chat"), Client);

    public Plan Plan(Operation op)
    {
        var r = Send(RequestAction.Plan, op);
        Assert.True(r.Ok, r.Message);
        return r.Plan!;
    }

    /// <summary>Plan then apply, as guilda-core does.</summary>
    public Response Apply(Operation op) => Send(RequestAction.Apply, op, Plan(op).Hash);

    public void Dispose()
    {
        Builds.Dispose();
        if (Directory.Exists(Dir))
        {
            Directory.Delete(Dir, recursive: true);
        }
    }
}
