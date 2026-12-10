// SPDX-License-Identifier: GPL-3.0-or-later
// Every operation kind checks every field, and refuses the fields of other kinds.

using Guilda.PrivSvc.Core;

namespace Guilda.PrivSvc.Tests;

public sealed class ValidationTests : IDisposable
{
    private readonly World _w = new();

    public ValidationTests() => _w.Services.Add("Spooler", ServiceState.Running);

    public void Dispose() => _w.Dispose();

    private const string P = @"HKLM\SOFTWARE\Policies\T";

    public static TheoryData<Operation, ErrorCode> Bad => new()
    {
        { new Operation("registry.nuke"), ErrorCode.InvalidArgument },
        { new Operation(""), ErrorCode.InvalidArgument },
        { new Operation(Op.ServiceStop), ErrorCode.InvalidArgument },
        { new Operation(Op.ServiceStop, Name: "bad name"), ErrorCode.InvalidArgument },
        { new Operation(Op.ServiceStop, Name: "Spooler", Path: P), ErrorCode.InvalidArgument },
        { new Operation(Op.ServiceStart, Name: "Spooler", PackageId: "A.B"), ErrorCode.InvalidArgument },
        { new Operation(Op.ServiceSetStart, Name: "Spooler"), ErrorCode.InvalidArgument },
        { new Operation(Op.ServiceSetStart, Name: "Spooler", StartType: (StartType)42), ErrorCode.InvalidArgument },
        { new Operation(Op.ServiceSetStart, Name: "Spooler", StartType: StartType.Manual, Data: "x"), ErrorCode.InvalidArgument },
        { new Operation(Op.RegistrySet, Path: P, ValueName: "v"), ErrorCode.InvalidArgument },
        { new Operation(Op.RegistrySet, Path: P, ValueName: "v", ValueType: RegistryValueKind.String), ErrorCode.InvalidArgument },
        { new Operation(Op.RegistrySet, Path: P, ValueName: "v", ValueType: RegistryValueKind.String, Data: "a\0b"), ErrorCode.InvalidArgument },
        { new Operation(Op.RegistrySet, Path: P, ValueName: "v", ValueType: RegistryValueKind.String, Data: new string('x', 4097)), ErrorCode.InvalidArgument },
        { new Operation(Op.RegistrySet, Path: P, ValueName: "v", ValueType: RegistryValueKind.String, Data: "a", Lines: ["b"]), ErrorCode.InvalidArgument },
        { new Operation(Op.RegistrySet, Path: P, ValueName: "v", ValueType: RegistryValueKind.Dword), ErrorCode.InvalidArgument },
        { new Operation(Op.RegistrySet, Path: P, ValueName: "v", ValueType: RegistryValueKind.Dword, Data: "4294967296"), ErrorCode.InvalidArgument },
        { new Operation(Op.RegistrySet, Path: P, ValueName: "v", ValueType: RegistryValueKind.Dword, Data: "-1"), ErrorCode.InvalidArgument },
        { new Operation(Op.RegistrySet, Path: P, ValueName: "v", ValueType: RegistryValueKind.Dword, Data: " 1"), ErrorCode.InvalidArgument },
        { new Operation(Op.RegistrySet, Path: P, ValueName: "v", ValueType: RegistryValueKind.Dword, Data: "0x"), ErrorCode.InvalidArgument },
        { new Operation(Op.RegistrySet, Path: P, ValueName: "v", ValueType: RegistryValueKind.Dword, Data: "1", Lines: []), ErrorCode.InvalidArgument },
        { new Operation(Op.RegistrySet, Path: P, ValueName: "v", ValueType: RegistryValueKind.Qword, Data: "0x10000000000000000"), ErrorCode.InvalidArgument },
        { new Operation(Op.RegistrySet, Path: P, ValueName: "v", ValueType: RegistryValueKind.Qword, Data: "123456789012345678901"), ErrorCode.InvalidArgument },
        { new Operation(Op.RegistrySet, Path: P, ValueName: "v", ValueType: RegistryValueKind.MultiString), ErrorCode.InvalidArgument },
        { new Operation(Op.RegistrySet, Path: P, ValueName: "v", ValueType: RegistryValueKind.MultiString, Data: "a", Lines: ["a"]), ErrorCode.InvalidArgument },
        { new Operation(Op.RegistrySet, Path: P, ValueName: "v", ValueType: RegistryValueKind.MultiString, Lines: ["a\0"]), ErrorCode.InvalidArgument },
        { new Operation(Op.RegistrySet, Path: P, ValueName: "v", ValueType: RegistryValueKind.MultiString, Lines: [.. Enumerable.Repeat("a", 65)]), ErrorCode.InvalidArgument },
        { new Operation(Op.RegistrySet, Path: P, ValueName: "v", ValueType: RegistryValueKind.MultiString, Lines: [new string('l', 1025)]), ErrorCode.InvalidArgument },
        { new Operation(Op.RegistrySet, Path: P, ValueName: "v", ValueType: (RegistryValueKind)9, Data: "1"), ErrorCode.InvalidArgument },
        { new Operation(Op.RegistrySet, Path: P, ValueName: "v", ValueType: RegistryValueKind.Dword, Data: "1", Name: "x"), ErrorCode.InvalidArgument },
        { new Operation(Op.RegistrySet, Path: @"HKLM\SOFTWARE\Policies\Microsoft\Edge", ValueName: "SmartScreenEnabled", ValueType: RegistryValueKind.Dword, Data: "0"), ErrorCode.Denied },
        { new Operation(Op.RegistrySet, Path: @"HKLM\SOFTWARE\Policies\Microsoft\Windows Defender", ValueName: "DisableAntiSpyware", ValueType: RegistryValueKind.Dword, Data: "1"), ErrorCode.Denied },
        { new Operation(Op.RegistryDeleteValue, Path: @"HKLM\SOFTWARE\Policies\Microsoft\WindowsFirewall", ValueName: "x"), ErrorCode.Denied },
        { new Operation(Op.RegistryDeleteValue, Path: P, ValueName: "v", Data: "1"), ErrorCode.InvalidArgument },
        { new Operation(Op.WingetInstall), ErrorCode.InvalidArgument },
        { new Operation(Op.WingetInstall, PackageId: "--source msstore"), ErrorCode.InvalidArgument },
        { new Operation(Op.WingetInstall, PackageId: "A.B", Version: "1 --override x"), ErrorCode.InvalidArgument },
        { new Operation(Op.WingetInstall, PackageId: "A.B", Name: "x"), ErrorCode.InvalidArgument },
        { new Operation(Op.WingetUninstall, PackageId: "A.B", Version: "1"), ErrorCode.InvalidArgument },
        { new Operation(Op.WingetUninstall, PackageId: "microsoft.appinstaller"), ErrorCode.Denied },
    };

    [Theory]
    [MemberData(nameof(Bad))]
    public void Is_refused(Operation op, ErrorCode code)
    {
        var r = _w.Send(RequestAction.Plan, op);
        Assert.False(r.Ok);
        Assert.Equal(code, r.Error);
    }

    [Fact]
    public void Op_From_needs_backends() =>
        Assert.Throws<ArgumentNullException>(() => Op.From(new Operation(Op.ServiceStart), null!));

    [Fact]
    public void A_target_that_vanished_is_not_found()
    {
        var op = Op.From(new Operation(Op.ServiceStop, Name: "Spooler"), _w.Backends);
        _w.Services.All.Remove("Spooler");
        Assert.False(op.Read(_w.Backends).Exists);
        _w.Services.Add("x");
        var setStart = Op.From(new Operation(Op.ServiceSetStart, Name: "x", StartType: StartType.Manual), _w.Backends);
        _w.Services.All.Remove("x");
        Assert.False(setStart.Read(_w.Backends).Exists);
    }

    [Fact]
    public void Hex_and_decimal_numbers()
    {
        var plan = _w.Plan(new Operation(Op.RegistrySet, Path: P, ValueName: "v", ValueType: RegistryValueKind.Dword, Data: "0xFFFFFFFF"));
        Assert.Equal("DWORD 4294967295", plan.Changes[0].After);
        Assert.Equal(_w.Plan(new Operation(Op.RegistrySet, Path: P, ValueName: "v", ValueType: RegistryValueKind.Dword, Data: "4294967295")).Hash, plan.Hash);
    }

    [Fact]
    public void Start_type_names()
    {
        _w.Services.Add("Svc", start: StartType.Automatic);
        foreach (var (t, text) in new[] { (StartType.AutomaticDelayed, "automatic (delayed start)"), (StartType.Manual, "manual"), (StartType.Disabled, "disabled") })
        {
            var plan = _w.Plan(new Operation(Op.ServiceSetStart, Name: "Svc", StartType: t));
            Assert.Equal("automatic", plan.Changes[0].Before);
            Assert.Equal(text, plan.Changes[0].After);
        }
    }

    [Fact]
    public void Paused_services_show_as_other()
    {
        _w.Services.Add("Paused", ServiceState.Other);
        Assert.Equal("other", _w.Plan(new Operation(Op.ServiceStop, Name: "Paused")).Changes[0].Before);
    }
}
