# Installing GuildaOS software (W2 profiles)

Requirements: elevated PowerShell 7 and Internet access. **Try it in the test VM first** ([guide](test-vm.md)).

| Profile | Contents |
|---|---|
| `essentials` | PowerShell 7, PowerToys, Git, 7-Zip, Sysinternals, WinDirStat, Everything, KeePassXC, VLC, **Claude Desktop**, Windows Sandbox |
| `web` | **Brave**, **Chrome**, Firefox, Thunderbird with privacy policies. Optional: Tor Browser, yt-dlp |
| `office` | **Microsoft 365 Apps for enterprise** (es-ES, en-US, ca-ES), SumatraPDF, GIMP, Inkscape. Optional: LibreOffice, Krita, Scribus, Obsidian, Joplin |
| `dev` | Includes `essentials`. **VS Code with telemetry off by policy**, Claude Code, CLI tools, Python/uv, Node LTS, Go, Rust, Java 25, .NET 10, Podman, WSL2 Ubuntu 26.04, Hyper-V. Optional: Build Tools, Visual Studio Community, JetBrains Toolbox, Docker Desktop, Ollama, llama.cpp |
| `lite` | `base` + `essentials` + `maintenance`. For PCs with 8 GB |
| `standard` | `base` + `essentials` + `web` + `office`, no development. For PCs with 8 GB |
| `full` | `base` + `web` + `office` + `dev`. Best with 16 GB |
| `business` | `standard` + Teams + maintenance; new Windows versions wait 30 days ([performance](performance.md)) |
| `gaming` | `lite` + Steam + maintenance ([performance](performance.md)) |
| `maintenance` | Storage Sense by policy. Included by `lite`, `standard`, `full`, `business` and `gaming` |

Which one suits your PC? See [Compatibility](compatibility.md).

```powershell
.\provisioning\Invoke-GuildaProvision.ps1 -Profile full -WhatIf
.\provisioning\Invoke-GuildaProvision.ps1 -Profile full
.\provisioning\Invoke-GuildaProvision.ps1 -Profile office -IncludeOptional office.libreoffice
.\provisioning\Invoke-GuildaProvision.ps1 -Undo        # uninstalls what the last run installed
```

- Everything comes from **winget**, which checks each installer's SHA-256. No Chocolatey or Scoop.
- Packages you already had are left alone at any version. Upgrade with `winget upgrade --all`.
- The `Microsoft.WinGet.Client` module is installed from the PowerShell Gallery on first use.
- **Microsoft 365**: installed with the Office Deployment Tool (64-bit, Current Channel; no Teams,
  Skype for Business or the retired Publisher). Nothing is activated: open Word and sign in with your
  work or school account. Office diagnostic data is set to *Neither*; optional connected
  experiences, surveys and feedback are off.
- **Browsers** show "Managed by your organization" because of their policies; check
  `brave://policy` and `chrome://policy`. Choose the default browser yourself in Settings > Apps >
  Default apps: Windows has no supported scripted way to set it.
- **VS Code** telemetry is greyed out: the machine policy `TelemetryLevel = off` sets it.
- **WSL**: open *Ubuntu 26.04* from Start to create your Linux user. `-Undo` does not delete the
  distribution; run `wsl --unregister Ubuntu-26.04` yourself if you want it gone.

Acceptance in the VM: `Test-GuildaWinGetIds.ps1` finds every id; `full` applies and a second run
changes nothing; every app opens; `claude doctor` is clean; `winget upgrade --all` is clean;
Windows Update still works.
