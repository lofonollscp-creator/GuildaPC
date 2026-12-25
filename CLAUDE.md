# CLAUDE.md — GuildaOS (Windows 11 edition)

Operational summary for AI agents working on this repository. The full, authoritative
specification is [`docs/spec/GuildaOS-Windows-spec.md`](docs/spec/GuildaOS-Windows-spec.md);
read it before starting a milestone. Decisions taken since then are recorded in
[`docs/decisions/`](docs/decisions/) and **override the spec where they differ**.

## How to work here

1. **Ask the owner** (AskUserQuestion, recommended option first, max 4 per round) when
   a design choice has several reasonable options, when something in the spec is ambiguous
   or no longer true, before anything irreversible / costly / security- or license-relevant,
   and at the **start and end of every milestone**. Decide trivial things yourself and note
   them in the ADR or the commit.
2. **Verify before asserting.** Check ⚠️ items against current reality and log the result in
   [`docs/verification/`](docs/verification/), with sources.
3. **Milestones** W0–W10 (spec §11), then W11 (ADR-0022). Close each one with green tests, a commit and a summary of
   done vs pending, plus a learning note with exercises in `docs/learning/` (spec §16).
4. **Everything is tested in a VM first** (Hyper-V or QEMU/KVM, `tools/vm/`) before any physical
   PC, following the promotion path in spec §16.7.
5. Code, comments and commits in **English**; user docs in **Spanish and English**.

## Hard rules

- No secrets in the repo or in generated images. No API keys preinstalled.
- No Windows images or binaries are committed or published (ADR-0002). `*.iso`, `*.wim`,
  `*.vhdx`, `*.qcow2` are git-ignored on purpose.
- No activation bypass, KMS emulators, cracks or license-check patches. Ever.
- Never disable Defender, Firewall, UAC, SmartScreen, BitLocker, Secure Boot or VBS/HVCI, never
  touch `bcdedit`/boot, SAM/LSA, disk partitioning or credentials from automation (spec §3.5).
- Do not remove servicing, Windows Update, Defender or WebView2 from images.
- Do not modify the signed boot manager of installation media (Secure Boot, see ADR-0006 notes
  on the 2023 CA transition).
- Every source file carries an `SPDX-License-Identifier` header matching [`LICENSING.md`](LICENSING.md).

## Conventions

- PowerShell 7 (`#Requires -Version 7.4`), `Set-StrictMode -Version Latest`,
  `$ErrorActionPreference = 'Stop'`, `[CmdletBinding(SupportsShouldProcess)]` on anything that
  changes state, so `-WhatIf` works. Lint with `PSScriptAnalyzerSettings.psd1`.
- Bash: `set -Eeuo pipefail`, shellcheck clean, a `--dry-run` mode for anything that changes state.
- Python (W4+): 3.12+, `ruff`, `mypy --strict`, pytest.
- Logs go through `tools/common/Guilda.Common.psm1` (`Write-GuildaLog`).

## Commands

```bash
pwsh ./build.ps1              # lint + all tests
pwsh ./build.ps1 -Task Lint
pwsh ./build.ps1 -Task Test
```

## Where things are

| Need | Path |
|---|---|
| Decisions | `docs/decisions/NNNN-*.md` |
| ⚠️ verification log | `docs/verification/` |
| Windows vs Linux learning journal | `docs/learning/windows-vs-linux.md` |
| Test VMs | `tools/vm/hyperv/`, `tools/vm/qemu/`; VMware is manual only (`docs/user/{es/vm-vmware,en/vmware-vm}.md`) |
| Expected official ISO hashes | `builder/manifests/iso-hashes.json` |
| Metrics experiments | `learning/metrics/` |
| Provisioning engine / profiles | `provisioning/modules/Guilda.Provision/`, `provisioning/profiles/*.psd1` (ADR-0009, ADR-0010) |
| Software profiles / winget id check | `provisioning/profiles/{essentials,web,office,dev,full}.psd1`, `tools/software/` |
| Unattended install generator | `provisioning/unattend/` |
| Branding sources / generated assets | `provisioning/branding/` (`tools/branding/build_assets.py`) |
| ISO builder (stages, update manifest, drivers) | `builder/New-GuildaIso.ps1`, `builder/stages/`, `builder/manifests/updates.json`, `builder/drivers/` (ADR-0011) |
| AI core / CLI (Python, `pip install -e src/guilda-core[dev] -e src/guilda-cli -e src/guilda-mcp`) | `src/guilda-core/`, `src/guilda-cli/` (ADR-0012) |
| Privileged service (.NET 10, `dotnet test --solution src/guilda-privsvc/Guilda.PrivSvc.slnx`) / installer | `src/guilda-privsvc/`, `provisioning/privsvc/` (ADR-0013) |
| Protocol v1 schema / conformance vectors | `src/guilda-core/protocol/` (ADR-0014) |
| WinUI 3 shell / client library (`dotnet test --solution src/guilda-ui/winui/Guilda.Ui.slnx`) | `src/guilda-ui/winui/` (ADR-0014) |
| GuildaAI PowerShell module (Ctrl+G, Terminal profile) | `src/guilda-pwsh/GuildaAI/` |
| Tauri chat window (Rust client + Svelte 5, `cargo test --workspace`, `npm test` in `app/`) | `src/guilda-ui/tauri/` (ADR-0015) |
| Explorer menu DLL / sparse package / VM-only install script | `src/guilda-ui/explorer/`, `provisioning/explorer/` (ADR-0015) |
| MCP server (`pip install -e src/guilda-mcp`) | `src/guilda-mcp/` (ADR-0016) |
| System CLAUDE.md, skills, Claude Code setup script | `provisioning/claude/` (ADR-0016) |
| Pentest profile, `tools.toml` + installer (Kali apt, pinned downloads) | `provisioning/profiles/pentest.psd1`, `provisioning/pentest/` (ADR-0017) |
| Isolated Hyper-V lab (Private switch, Kali + DVWA/Juice Shop) | `tools/lab/` (ADR-0017) |
| Pentest scope store (`guilda scope`) | `src/guilda-core/guilda_core/scope.py` (ADR-0017) |
| Local packages: format, checker (`Test-GuildaLocalPackage`) | `provisioning/local/` (ADR-0018) |
| Local package repo and `local_*` tools (`guilda local`) | `src/guilda-core/guilda_core/localrepo.py`, `guilda_core/tools/local.py` (ADR-0018) |
| Overlay / ISO rebuild operations, build job | `src/guilda-privsvc/src/Guilda.PrivSvc.Core/LocalOperations.cs`, `BuildJobs.cs`, host `OverlayBackend.cs`, `IsoBuildJob.cs` (ADR-0018) |
| Version (single source), changelog, roadmap | `VERSION`, `CHANGELOG.md`, `ROADMAP.md`; bump with `Set-GuildaVersion` (`tools/release/Guilda.Release.psm1`) (ADR-0019) |
| Release bundle, installer, updater, release workflow | `tools/release/` (`Build-GuildaRelease.ps1`, `Install-GuildaOS.ps1`, `Update-GuildaOS.ps1`, `Guilda.Bundle.psm1`), `.github/workflows/release.yml` (ADR-0019) |
| `guilda update` (GitHub Releases feed) | `src/guilda-core/guilda_core/update.py` (ADR-0019) |
| Developer guides (add a provider / tool / profile) | `docs/dev/` |
| Supply chain: SHA-pinned actions, Dependabot, wheelhouse hash lock (`Update-GuildaWheelhouseLock.ps1`, `check_wheelhouse_lock.py`) | `.github/dependabot.yml`, `tools/release/wheelhouse/` (ADR-0020) |
| Final ISO (release bundle + Python inside, installed at first sign-in) | `builder/New-GuildaFinalIso.ps1` (one command), `builder/stages/01-verify.ps1`, `06-inject.ps1`, `07-unattend.ps1`, `docs/user/{es/iso-final,en/final-iso}.md` (ADR-0021) |
| Hardware check (read-only), first sign-in profile menu, `lite`/`standard` profiles | `provisioning/hardware/` (`Test-GuildaHardware.ps1`), `provisioning/Select-GuildaProfile.ps1`, `docs/user/{es/compatibilidad,en/compatibility}.md` (ADR-0021 amendment) |
| Performance tools (`guilda health/startup/gamemode/bench/gaming`), PresentMon pin; `business`/`gaming`/`maintenance` profiles; export a PC as a local package | `provisioning/performance/`, `src/guilda-core/guilda_core/performance.py`, `provisioning/profiles/`, `provisioning/local/Export-GuildaMachineProfile.ps1` (ADR-0022) |
| PC tools (`guilda security/backup/apps/check/schedule/report/fleet/net/ai`), shell PC panel | `provisioning/performance/Guilda.{Security,Backup,Apps,Fleet,Network,LocalAI}.psm1`, `src/guilda-ui/winui/src/Guilda.Ui.Client/PerformanceViewModel.cs`, `Guilda.Ui.Shell/PerformanceWindow.xaml` (ADR-0023) |
| Threat model | `docs/security/threat-model.md` |
