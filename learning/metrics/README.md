# Measurable experiments

Scripts that record system metrics before and after each change (spec §16.5). Results are JSON
files in `results/`, committed so that the history of the experiment is kept (they contain no
secrets: counts, sizes, OS version and machine name).

```powershell
# inside the VM/PC, elevated PowerShell 7
.\learning\metrics\Get-GuildaSystemMetrics.ps1 -Label w0-clean -SettleSeconds 300
.\learning\metrics\Compare-GuildaMetrics.ps1 -Before results\<a>.json -After results\<b>.json -AsMarkdown
```

Use the same `-SettleSeconds` value for every snapshot you want to compare (300 s after a reboot
is recommended). Metrics: RAM in use, processes, services (total / running / automatic), scheduled
tasks (total / enabled), Appx packages (installed / provisioned), system drive usage and the last
boot duration (event 100).
