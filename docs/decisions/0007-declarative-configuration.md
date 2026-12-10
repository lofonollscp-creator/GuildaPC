# ADR-0007: Declarative configuration — WinGet Configuration on DSC v3, PowerShell modules, LGPO

- **Status:** accepted (to be validated in W1)
- **Date:** 2026-12-10
- **Milestone:** W0 (implemented in W1)

## Context

Verified 2026-12: **Microsoft DSC v3 is GA** (3.3.0, September 2026; it adds a Registry adapter and
improvements to the firewall resources). `winget configure` runs on DSC 3, and recent WinGet
versions export **only the v3 document layout**, which cannot be mixed with the older layout in one
file. The `Microsoft.WinGet.DSC` module must be installed before `winget configure`.

## Decision

- Profiles are `provisioning/profiles/<name>.dsc.yaml` in the **DSC v3 layout only**.
- Logic that DSC resources do not cover lives in PowerShell modules with idempotent
  `Get-/Test-/Set-` functions, wrapped as DSC resources or called from `Invoke-GuildaProvision.ps1`.
- Local Group Policy is applied with **`LGPO.exe`** (Microsoft Security Compliance Toolkit),
  downloaded at provision time and hash-checked, never committed. Where a CSP or documented registry
  value exists, it is preferred.
- Idempotency is a test requirement: a second run reports zero changes (W1 acceptance).

## Consequences

The DSC v3 tooling is still evolving: pin `winget`, `dsc` and module versions in a manifest and
revisit them at each milestone.
