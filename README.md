# GuildaOS — Windows 11 edition

> **ES** · Una capa de personalización para Windows 11, con ofimática, desarrollo, pentesting y un asistente de IA integrado que puede modificar el sistema de forma controlada, trazable y reversible.
>
> **EN** · A customization layer for Windows 11, with office, development and pentesting tooling plus an integrated AI assistant that can change the system in a controlled, auditable and reversible way.

GuildaOS **is not an alternative Windows**. "Windows" is a Microsoft trademark. This
repository holds only the *code* of the layer and of a local image builder. Every user supplies
their own official Windows ISO and their own license, and **modified Windows images are
never redistributed** (see [ADR-0002](docs/decisions/0002-windows-edition-and-licensing.md)).

## Status

| Milestone | Scope | State |
|---|---|---|
| **W0** | Repository, ADRs, ⚠️ verification, reproducible test VMs (Hyper-V + QEMU/KVM) | ✅ code done · ⏳ VM run on the owner's machine |
| **W1** | Provisioning engine with journal/undo, `base` profile (privacy, Copilot/Recall off, branding), autounattend | ✅ code done · ⏳ VM acceptance |
| **W2** | Software profiles (essentials, web, office, dev, full): Brave, Chrome, VS Code (telemetry off by policy), Claude Desktop/Code, Microsoft 365 Apps, toolchains, WSL2 | ✅ code done · ⏳ VM acceptance |
| **W3** | Local ISO builder: verified official ISO → integrated updates, conservative debloat, GuildaOS layer, `autounattend.xml`, hybrid BIOS+UEFI ISO ([guide](docs/user/en/builder.md)) | ✅ code done · ⏳ VM acceptance |
| **W4** | AI core (`guilda-core`) and `guilda` CLI: Claude (Sonnet 5.5 default), OpenAI, Mistral, Gemini, OpenRouter, Ollama, OpenAI-compatible; opt-in provider fallback; cost estimates; T0/T1 tools with undo; keys in Credential Manager ([guide](docs/user/en/assistant.md)) | ✅ code done · ⏳ real-provider check |
| **W5** | `GuildaPrivSvc`: privileged Windows service with a typed API (services, HKLM policies, winget), pipe restricted to `GuildaUsers`, plan hashes, double approval, exact undo (`guilda undo --system`), daily restore point, hash-chained audit; T2 tools in the assistant ([guide](docs/user/en/system-changes.md), [ADR-0013](docs/decisions/0013-guilda-privsvc.md), [threat model](docs/security/threat-model.md)) | ✅ code done · ⏳ VM check |
| **W6** | The UI: `guilda-core` daemon with JSON-RPC protocol v1 and conformance vectors; WinUI 3 shell (tray, Ctrl+Alt+Space, chat, approve/reject/undo, toasts, DPAPI-encrypted history); `GuildaAI` PowerShell module (Ctrl+G) and a Windows Terminal profile ([chat guide](docs/user/en/chat-window.md), [terminal guide](docs/user/en/terminal.md), [ADR-0014](docs/decisions/0014-ui-shell-and-protocol.md)) | ✅ code done · ⏳ VM check |
| **W6b** | Attachments (protocol 1.1, files read by the daemon with type and size limits); Tauri 2 chat window (Svelte 5, the Rust side owns the pipe, `guilda ui set tauri`); "Ask Guilda" in the File Explorer menu (Rust COM DLL, sparse package, VM-only test signing) ([Explorer guide](docs/user/en/explorer-menu.md), [ADR-0015](docs/decisions/0015-tauri-explorer-attachments.md)) | ✅ code done · ⏳ VM check |
| **W7** | `guilda-mcp`: the GuildaOS tools for Claude Code and other MCP clients over stdio, under the same policy; system `CLAUDE.md` and five skills in Claude Code's managed folder; setup script ([Claude Code guide](docs/user/en/claude-code.md), [ADR-0016](docs/decisions/0016-mcp-and-claude-code.md)) | ✅ code done · ⏳ VM check |
| **W8** | Pentest: `pentest` profile (WSL Kali + Windows GUI tools) with a legal notice; `tools.toml` installer (Kali apt, hash-pinned downloads); isolated Hyper-V lab (Kali + DVWA/Juice Shop on a Private switch); `guilda scope` ([pentest guide](docs/user/en/pentest.md), [ADR-0017](docs/decisions/0017-pentest.md)) | ✅ code done · ⏳ VM check |
| **W9** | Self-modification: local packages (`Guilda.Local.*`: a profile plus an optional PowerShell module) in a git repository the assistant edits with typed tools (module edits always ask); checker with an AST scan; GuildaPrivSvc `overlay.apply` and `iso.rebuild` (official ISO only, no unattend); overrides by `Id`, shown as a diff, never merged ([guide](docs/user/en/local-packages.md), [ADR-0018](docs/decisions/0018-self-modification.md)) | ✅ code done · ⏳ VM check |
| **W10** | Release: one `VERSION` for every component; a release bundle (manifest with SHA-256 of every file, `SHA256SUMS`, CycloneDX SBOM, GitHub build attestations); `Install-GuildaOS.ps1` (checks, components, no downgrade, publisher pinning); `guilda update` from GitHub Releases through an admin-only copy; release workflow with Azure Artifact Signing ready behind a switch and **draft-only** releases; developer guides and [ROADMAP](ROADMAP.md) ([install guide](docs/user/en/install-and-update.md), [release guide](docs/user/en/release.md), [ADR-0019](docs/decisions/0019-release.md)) | ✅ code done · ⏳ VM check · ⏳ signing account · rc.1 draft |
| **Final ISO** | The release bundle and Python inside the ISO, checked by the builder and installed at the first sign-in with the full profile ([guide](docs/user/en/final-iso.md), [ADR-0021](docs/decisions/0021-release-in-iso.md)) | ✅ code done · ⏳ first real build and VM check |

Full specification: [`docs/spec/GuildaOS-Windows-spec.md`](docs/spec/GuildaOS-Windows-spec.md).
Operational summary for AI agents: [`CLAUDE.md`](CLAUDE.md).

## Repository layout (grows milestone by milestone)

```
docs/            ADRs, spec, verification log, learning notes, user docs (es/en)
learning/        measurable experiments (metrics scripts and results)
tools/vm/        reproducible test VMs: hyperv/ (PowerShell module) and qemu/ (bash)
tools/common/    shared PowerShell helpers (logging, hash verification)
tools/software/  winget id checker and DSC v3 exporter for the software profiles
tools/release/   (W10) version tool, release bundle builder, installer and updater
builder/         (W3) local ISO builder: New-GuildaIso.ps1, stages/01..10, manifests/ (ISO hashes, updates)
provisioning/    (W1) post-install layer applied to official Windows 11
src/             (W4+) guilda-core, guilda-privsvc, guilda-ui, guilda-cli, guilda-mcp
tests/           Pester and shell tests
```

## Quick start (W0): a clean Windows 11 test VM

On Windows 11 Pro with Hyper-V (elevated PowerShell 7):

```powershell
Import-Module .\tools\vm\hyperv\GuildaTestVM.psm1
New-GuildaTestVM -Name guilda-w0 -IsoPath D:\iso\Win11_Eval.iso -ExpectedSha256 <sha256-from-microsoft>
# install Windows in the VM console, shut it down, then:
Save-GuildaVMBaseline -Name guilda-w0
```

On Linux with QEMU/KVM:

```bash
tools/vm/qemu/guilda-vm.sh create --name guilda-w0 --iso ~/iso/Win11_Eval.iso --sha256 <sha256>
tools/vm/qemu/guilda-vm.sh start --name guilda-w0
tools/vm/qemu/guilda-vm.sh baseline --name guilda-w0
```

Step-by-step guides: [es](docs/user/es/vm-de-pruebas.md) · [en](docs/user/en/test-vm.md).

## Applying the layer (W1)

```powershell
.\provisioning\Invoke-GuildaProvision.ps1 -Profile base -WhatIf   # preview
.\provisioning\Invoke-GuildaProvision.ps1 -Profile base           # apply (elevated)
.\provisioning\Invoke-GuildaProvision.ps1 -Undo                   # revert the last run
```

Guides: [es](docs/user/es/provisioning.md) · [en](docs/user/en/provisioning.md).

## Installing the software (W2)

```powershell
.\provisioning\Invoke-GuildaProvision.ps1 -Profile full -WhatIf   # base + web + office + dev
.\provisioning\Invoke-GuildaProvision.ps1 -Profile full -IncludeOptional office.libreoffice
```

Guides: [es](docs/user/es/software.md) · [en](docs/user/en/software.md).

## Building a local ISO (W3)

Needs the Windows ADK (Deployment Tools), your official Windows 11 ISO and the PowerShell 7 x64 MSI.
The ISO stays on your machine; test it in a VM first.

```powershell
.\builder\New-GuildaIso.ps1 -IsoPath D:\iso\win11.iso -ExpectedSha256 <sha256> -ImageName 'Windows 11 Pro' `
    -PowerShellMsiPath D:\dl\PowerShell-7.x.y-win-x64.msi -WhatIf
```

Guides: [es](docs/user/es/builder.md) · [en](docs/user/en/builder.md).

## The assistant (W4)

```powershell
python -m pip install -e src/guilda-core -e src/guilda-cli
guilda key set anthropic
guilda chat "¿Cuánto espacio libre tengo?"
```

Guides: [es](docs/user/es/asistente.md) · [en](docs/user/en/assistant.md).

## System changes (W5)

```powershell
dotnet publish src/guilda-privsvc/src/Guilda.PrivSvc -c Release -r win-x64 --self-contained false -o out/privsvc
.\provisioning\privsvc\Install-GuildaPrivSvc.ps1 -SourcePath out\privsvc -Member $env:USERNAME   # elevated, in the VM
guilda undo --system --list
```

Guides: [es](docs/user/es/cambios-de-sistema.md) · [en](docs/user/en/system-changes.md).

## Chat window and terminal (W6)

```powershell
[Environment]::SetEnvironmentVariable('GUILDA_CORE_PYTHON', "$PWD\.venv\Scripts\pythonw.exe", 'User')
dotnet build src/guilda-ui/winui/src/Guilda.Ui.Shell -c Release -p:Platform=x64   # then start GuildaShell.exe
Import-Module ./src/guilda-pwsh/GuildaAI/GuildaAI.psd1; Enable-GuildaKeyHandler  # Ctrl+G in PowerShell
```

Guides: chat window [es](docs/user/es/ventana-de-chat.md) · [en](docs/user/en/chat-window.md); terminal
[es](docs/user/es/terminal.md) · [en](docs/user/en/terminal.md).

## Attachments, the Tauri window and the Explorer menu (W6b)

```powershell
guilda ui set tauri       # use the Tauri chat window (guilda-chat.exe next to GuildaShell.exe); restart the shell
.\provisioning\explorer\Install-GuildaExplorerMenu.ps1 -InstallPath <shell folder> -WhatIf   # test VM only, elevated
```

Guides: Explorer menu [es](docs/user/es/menu-del-explorador.md) · [en](docs/user/en/explorer-menu.md); attachments and
the Tauri window are in the chat window guide.

## Claude Code (W7)

```powershell
pip install -e src/guilda-mcp
.\provisioning\claude\Install-GuildaClaudeCode.ps1 -Scope System   # elevated: CLAUDE.md and skills
.\provisioning\claude\Install-GuildaClaudeCode.ps1 -Scope User     # registers guilda-mcp in Claude Code
```

Guides: [es](docs/user/es/claude-code.md) · [en](docs/user/en/claude-code.md).

## Pentest (W8)

> Only for systems you own or have written permission to test. Defender stays on.

```powershell
.\provisioning\Invoke-GuildaProvision.ps1 -Profile pentest -AcceptLegalNotice
.\provisioning\pentest\Install-GuildaPentestTools.ps1 -AcceptLegalNotice   # Kali packages in WSL
Import-Module .\tools\lab\GuildaLab.psm1; New-GuildaLab ...; Complete-GuildaLab   # isolated lab
guilda scope add 10.66.66.0/24 --note "My own lab VMs"
```

Guides: [es](docs/user/es/pentest.md) · [en](docs/user/en/pentest.md).

## Your own changes (W9)

```powershell
guilda local init                                  # %USERPROFILE%\guildaos-local, a git repository
guilda local validate Guilda.Local.MyTools         # the assistant writes packages; you can too
guilda local apply Guilda.Local.MyTools            # into the overlay (Windows asks)
.\provisioning\Invoke-GuildaProvision.ps1 -LocalPackage Guilda.Local.MyTools
guilda local build Guilda.Local.MyTools --iso D:\iso\Win11.iso --edition "Windows 11 Pro"
```

Guides: [es](docs/user/es/paquetes-locales.md) · [en](docs/user/en/local-packages.md).

## Installing a release (W10)

Download `GuildaOS-<version>-win-x64.zip` and `SHA256SUMS` from the Releases page, check the hash, unpack,
then in an elevated PowerShell 7:

```powershell
.\Install-GuildaOS.ps1 -WhatIf
.\Install-GuildaOS.ps1
guilda update --check
```

Guides: [es](docs/user/es/instalar-y-actualizar.md) · [en](docs/user/en/install-and-update.md). Publishing:
[es](docs/user/es/publicar-una-version.md) · [en](docs/user/en/release.md). What comes next:
[ROADMAP.md](ROADMAP.md). Changes: [CHANGELOG.md](CHANGELOG.md).

## Development

Contributor guide: [`docs/dev/development.md`](docs/dev/development.md), with how to
[add a provider](docs/dev/add-a-provider.md), [a tool](docs/dev/add-a-tool.md) and
[a profile](docs/dev/add-a-profile.md).

```bash
pwsh ./build.ps1            # lint + tests (PSScriptAnalyzer, Pester, ruff, mypy, pytest, dotnet, shellcheck)
pwsh ./build.ps1 -Task Lint
pwsh ./build.ps1 -Task Test
```

## License

Mixed, per component; see [`LICENSING.md`](LICENSING.md). Libraries are Apache-2.0,
applications and the builder are GPL-3.0-or-later.
