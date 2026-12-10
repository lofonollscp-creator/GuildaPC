// SPDX-License-Identifier: GPL-3.0-or-later
// Windows services through the Service Control Manager.

using System.ServiceProcess;
using Guilda.PrivSvc.Core;
using Microsoft.Win32;
using CoreStartType = Guilda.PrivSvc.Core.StartType;

namespace Guilda.PrivSvc;

internal sealed class ServiceBackend : IServiceBackend
{
    private static readonly TimeSpan Wait = TimeSpan.FromSeconds(60);

    public ServiceInfo? Find(string name)
    {
        using var sc = Open(name);
        if (sc is null)
        {
            return null;
        }
        var driver = (sc.ServiceType & (ServiceType.KernelDriver | ServiceType.FileSystemDriver | ServiceType.Adapter
            | ServiceType.RecognizerDriver)) != 0;
        var state = sc.Status switch
        {
            ServiceControllerStatus.Running => ServiceState.Running,
            ServiceControllerStatus.Stopped => ServiceState.Stopped,
            _ => ServiceState.Other,
        };
        return new ServiceInfo(sc.ServiceName, sc.DisplayName, driver, state, ReadStartType(sc));
    }

    public void StartService(string name)
    {
        using var sc = Open(name) ?? throw new PrivSvcException(ErrorCode.NotFound, $"there is no service '{name}'");
        sc.Start();
        sc.WaitForStatus(ServiceControllerStatus.Running, Wait);
    }

    public void StopService(string name)
    {
        using var sc = Open(name) ?? throw new PrivSvcException(ErrorCode.NotFound, $"there is no service '{name}'");
        // Never stop dependants implicitly: they may be protected. Windows refuses while they run.
        sc.Stop(stopDependentServices: false);
        sc.WaitForStatus(ServiceControllerStatus.Stopped, Wait);
    }

    public void SetStartType(string name, CoreStartType startType)
    {
        var sc = Path.Combine(Environment.SystemDirectory, "sc.exe");
        var result = ProcessRunner.Run(sc, Commands.ScConfigStart(name, startType), TimeSpan.FromMinutes(1));
        if (result.ExitCode != 0)
        {
            throw new PrivSvcException(ErrorCode.Failed, $"sc config failed ({result.ExitCode}): {result.Output.Trim()}");
        }
    }

    private static ServiceController? Open(string name)
    {
        var sc = new ServiceController(name);
        try
        {
            _ = sc.ServiceType; // throws when there is no such service
            return sc;
        }
        catch (InvalidOperationException)
        {
            sc.Dispose();
            return null;
        }
    }

    private static CoreStartType ReadStartType(ServiceController sc)
    {
        switch (sc.StartType)
        {
            case ServiceStartMode.Automatic:
                using (var key = Registry.LocalMachine.OpenSubKey($@"SYSTEM\CurrentControlSet\Services\{sc.ServiceName}"))
                {
                    return key?.GetValue("DelayedAutostart") is int delayed && delayed != 0
                        ? CoreStartType.AutomaticDelayed
                        : CoreStartType.Automatic;
                }
            case ServiceStartMode.Manual:
                return CoreStartType.Manual;
            case ServiceStartMode.Disabled:
                return CoreStartType.Disabled;
            default:
                // Boot and System start belong to drivers, which are refused before this matters.
                return CoreStartType.Automatic;
        }
    }
}
