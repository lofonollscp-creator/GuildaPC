# ADR-0004: Languages and runtimes

- **Status:** accepted (spec default, confirmed 2026-12-10)
- **Date:** 2026-12-10
- **Milestone:** W0

## Decision

| Area | Language / runtime | Why |
|---|---|---|
| Provisioning, builder, VM tooling, CLI module | **PowerShell 7.4+** (LTS line) | Native access to DISM, CIM, Hyper-V and registry cmdlets; `-WhatIf` support |
| Declarative configuration | **WinGet Configuration on Microsoft DSC v3** (GA, 3.3.0 in 2026-09) + `LGPO.exe` for local policies | See ADR-0007 |
| AI core, providers, MCP server | **Python 3.12+**, embedded isolated runtime in `C:\Program Files\GuildaOS\runtime`, shared with the Linux edition | Provider SDKs, code reuse |
| Privileged service `GuildaPrivSvc` | **.NET (current LTS)**, C# | Named pipes with ACLs, impersonation, VSS and the service control manager are first-class in .NET |
| UIs | C# (WinUI 3) and Rust + TypeScript (Tauri 2) | ADR-0003 |
| Linux tooling inside Windows | WSL2: **Ubuntu 26.04** (`wsl --install -d Ubuntu-26.04` or the official `.wsl` file) and **Kali** | Verified 2026-12 |

Task runner: `build.ps1` (plain PowerShell, cross-platform) instead of `just`/`psake`, which avoids one
more dependency on fresh Windows machines. Tests: **Pester 5.6+** (6.x in use), **pytest**, xUnit;
lint: **PSScriptAnalyzer**, **shellcheck**, **ruff**, **mypy --strict**, .NET analyzers.

## Consequences

Three toolchains (PowerShell, Python, .NET), plus Rust and Node for Tauri. CI needs Windows runners
for anything that touches Windows APIs. Pure logic is kept testable on Linux.
