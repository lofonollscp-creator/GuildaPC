// SPDX-License-Identifier: GPL-3.0-or-later
// GuildaPrivSvc: the only GuildaOS component with privileges (spec 8.5). Runs as a trimmed LocalSystem
// service (see provisioning/privsvc/Install-GuildaPrivSvc.ps1) and makes the narrow, typed, approved and
// reversible changes the assistant cannot make itself.
//
//   GuildaPrivSvc.exe                       run as the Windows service
//   GuildaPrivSvc.exe --verify-audit [PATH] check the audit log's hash chain (exit 0 = intact)

using Guilda.PrivSvc;
using Guilda.PrivSvc.Core;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;

var dataDirectory = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "GuildaOS", "privsvc");

if (args.Length > 0 && args[0] == "--verify-audit")
{
    var path = args.Length > 1 ? args[1] : Path.Combine(dataDirectory, "audit.jsonl");
    if (!File.Exists(path))
    {
        Console.Error.WriteLine($"{path}: not found");
        return 2;
    }
    var broken = AuditLog.Verify(path);
    Console.WriteLine(broken == 0 ? $"{path}: chain intact" : $"{path}: chain broken at line {broken}");
    return broken == 0 ? 0 : 1;
}

var builder = Host.CreateApplicationBuilder(args);
builder.Services.AddWindowsService(o => o.ServiceName = "GuildaPrivSvc");
var clock = new SystemClock();
builder.Services.AddSingleton(new BuildJobs(IsoBuildJob.Run, clock));
builder.Services.AddSingleton(sp => new Backends(
    new ServiceBackend(), new RegistryBackend(), new WingetBackend(), new RestorePoints(), new ConsentDialog(), clock,
    new OverlayBackend(), sp.GetRequiredService<BuildJobs>()));
builder.Services.AddSingleton(sp => new Engine(sp.GetRequiredService<Backends>(), dataDirectory));
builder.Services.AddHostedService<PipeServer>();
await builder.Build().RunAsync().ConfigureAwait(false);
return 0;
