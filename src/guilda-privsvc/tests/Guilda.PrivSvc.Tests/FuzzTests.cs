// SPDX-License-Identifier: GPL-3.0-or-later
// Seeded argument fuzzing (spec 11, W5): random and mutated input may only ever be refused with a
// PrivSvcException, and whatever is accepted must still satisfy the rules.

using System.Text;
using Guilda.PrivSvc.Core;

namespace Guilda.PrivSvc.Tests;

public sealed class FuzzTests : IDisposable
{
    private const int Rounds = 4000;
    private static readonly string[] Pieces =
    [
        "HKLM", "HKEY_LOCAL_MACHINE", "HKCU", "SOFTWARE", "Policies", "Microsoft", "Windows", "Windows Defender",
        "WindowsFirewall", "System", "GuildaOS", "Edge", "Brave", "..", ".", "", " ", "\\", "/", "\0", "\n", "ß",
        "İ", "ı", "Ⅿ", "​", "%SystemRoot%", "$", ";", "&", "|", "--", "\"", "SmartScreen", "A.B", "x",
    ];

    private readonly World _w = new();

    public void Dispose() => _w.Dispose();

    private static string RandomText(Random rng)
    {
        var sb = new StringBuilder();
        var n = rng.Next(0, 12);
        for (var i = 0; i < n; i++)
        {
            if (rng.Next(3) == 0)
            {
                sb.Append((char)rng.Next(0, 0x3000));
            }
            else
            {
                sb.Append(Pieces[rng.Next(Pieces.Length)]);
                if (rng.Next(2) == 0)
                {
                    sb.Append('\\');
                }
            }
        }
        return sb.ToString();
    }

    private static void OnlyRefusals(Action action)
    {
        try
        {
            action();
        }
        catch (PrivSvcException)
        {
            // a refusal is the expected answer to garbage
        }
    }

    [Fact]
    public void Registry_paths_either_fail_cleanly_or_satisfy_every_rule()
    {
        var rng = new Random(20261210);
        var accepted = 0;
        for (var i = 0; i < Rounds * 5; i++)
        {
            var input = rng.Next(2) == 0 ? RandomText(rng) : @"HKLM\SOFTWARE\Policies\" + RandomText(rng);
            string subKey;
            try
            {
                subKey = Rules.ParseRegistryPath(input);
            }
            catch (PrivSvcException)
            {
                continue;
            }
            accepted++;
            Assert.True(Rules.IsUnder(subKey, Rules.RegistryRoot) && subKey.Length > Rules.RegistryRoot.Length, input);
            Assert.DoesNotContain(Rules.DeniedRegistryPrefixes, d => subKey.StartsWith(d, StringComparison.OrdinalIgnoreCase));
            Assert.False(Rules.HasControlChars(subKey));
            Assert.DoesNotContain('/', subKey);
            Assert.All(subKey.Split('\\'), s => Assert.True(s.Length > 0 && s is not "." and not ".." && s.Trim() == s));
        }
        Assert.True(accepted > 100, $"only {accepted} accepted: the generator is too weak");
    }

    [Fact]
    public void Names_ids_and_versions_never_carry_switches_or_separators()
    {
        var rng = new Random(7);
        for (var i = 0; i < Rounds * 5; i++)
        {
            var s = RandomText(rng);
            foreach (var ok in new[] { Rules.IsValidServiceName(s), Rules.IsValidPackageId(s), Rules.IsValidVersion(s) })
            {
                if (ok)
                {
                    Assert.False(s.StartsWith('-') || s.Any(c => char.IsWhiteSpace(c) || char.IsControl(c) || c is '"' or ';' or '&' or '|' or '\\' or '/' or '%' or '$'), s);
                }
            }
            OnlyRefusals(() => Rules.ParseValueName(s));
            Assert.False(Rules.HasControlChars(Rules.SanitizeOrigin(s)));
        }
    }

    [Fact]
    public void Random_bytes_are_never_more_than_an_invalid_request()
    {
        var rng = new Random(42);
        for (var i = 0; i < Rounds; i++)
        {
            var bytes = new byte[rng.Next(0, 200)];
            rng.NextBytes(bytes);
            var ex = Assert.Throws<PrivSvcException>(() => Protocol.ParseRequest(bytes));
            Assert.Equal(ErrorCode.InvalidRequest, ex.Code);
        }
    }

    [Fact]
    public void Mutated_requests_reach_the_engine_and_are_answered_without_crashing()
    {
        var seeds = new[]
        {
            """{"v":1,"id":"1","action":"plan","operation":{"kind":"registry.set","path":"HKLM\\SOFTWARE\\Policies\\X","value_name":"A","value_type":"dword","data":"1"}}""",
            """{"v":1,"id":"1","action":"plan","operation":{"kind":"service.set_start","name":"Spooler","start_type":"disabled"}}""",
            """{"v":1,"id":"1","action":"plan","operation":{"kind":"winget.install","package_id":"Git.Git","version":"2.1"}}""",
            """{"v":1,"id":"1","action":"undo","entry_id":"20261210-090000-00001-abcdef"}""",
            """{"v":1,"id":"1","action":"apply","plan_hash":"00","operation":{"kind":"registry.delete_value","path":"HKLM\\SOFTWARE\\Policies\\X","value_name":"A"}}""",
        };
        _w.Services.Add("Spooler", ServiceState.Running);
        var rng = new Random(99);
        var parsed = 0;
        for (var i = 0; i < Rounds; i++)
        {
            var bytes = Encoding.UTF8.GetBytes(seeds[rng.Next(seeds.Length)]);
            for (var m = rng.Next(1, 4); m > 0; m--)
            {
                bytes[rng.Next(bytes.Length)] = (byte)rng.Next(32, 127);
            }
            Request request;
            try
            {
                request = Protocol.ParseRequest(bytes);
            }
            catch (PrivSvcException)
            {
                continue;
            }
            parsed++;
            var response = _w.Engine.Handle(request, _w.Client);
            Assert.True(response.Ok || response.Error is not null);
            Assert.True(response.Ok || response.Error != ErrorCode.Failed, response.Message);
        }
        Assert.True(parsed > 100, $"only {parsed} parsed");
        // Nothing was applied without a matching plan hash, so nothing changed and nobody was asked.
        Assert.Empty(_w.Consent.Asked);
        Assert.Empty(_w.Winget.Calls);
        Assert.Equal(2, _w.Registry.Keys.Count);
    }

    [Fact]
    public void Random_operations_through_the_engine_are_refused_or_planned()
    {
        var rng = new Random(3);
        _w.Services.Add("Spooler");
        string? Pick() => rng.Next(3) == 0 ? null : RandomText(rng);
        for (var i = 0; i < Rounds; i++)
        {
            var op = new Operation(
                rng.Next(4) == 0 ? RandomText(rng) : Op.Kinds[rng.Next(Op.Kinds.Count)],
                Name: rng.Next(2) == 0 ? "Spooler" : Pick(),
                StartType: rng.Next(2) == 0 ? (StartType)rng.Next(-1, 6) : null,
                Path: rng.Next(2) == 0 ? @"HKLM\SOFTWARE\Policies\" + RandomText(rng) : Pick(),
                ValueName: Pick(),
                ValueType: rng.Next(2) == 0 ? (RegistryValueKind)rng.Next(-1, 7) : null,
                Data: Pick(),
                Lines: rng.Next(3) == 0 ? [RandomText(rng), RandomText(rng)] : null,
                PackageId: rng.Next(2) == 0 ? "A.B" : Pick(),
                Version: Pick());
            var r = _w.Send(RequestAction.Plan, op);
            Assert.True(r.Ok || r.Error is ErrorCode.InvalidArgument or ErrorCode.InvalidRequest or ErrorCode.Denied or ErrorCode.NotFound,
                $"{r.Error}: {r.Message}");
        }
        Assert.Empty(_w.Consent.Asked);
    }
}
