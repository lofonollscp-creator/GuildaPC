# ADR-0001: Strategy — layer on official Windows 11 plus a local ISO builder

- **Status:** accepted (owner confirmed defaults, 2026-12-10)
- **Date:** 2026-12-10
- **Milestone:** W0

## Context

Windows is closed source: the kernel, shell and system components cannot be rebuilt.
Feature updates (an annual H2 release, delivered as an enablement package on 24H2/25H2,
see the verification log) can revert or break aggressive modifications. Microsoft's license
does not allow redistributing modified Windows images, even non-commercially.

## Decision

Two phases, both driven by the **same declarative, re-appliable configuration**:

- **Phase A — provisioning** (`provisioning/`, W1–W2): on top of an official Windows 11 install,
  `Invoke-GuildaProvision.ps1 -Profile <name>` applies policies, registry settings, packages,
  debloat lists and branding idempotently, with `-WhatIf` and full logging.
- **Phase B — local ISO builder** (`builder/`, W3): runs **on the license owner's Windows
  machine**, takes the owner's official ISO (hash-checked), services it offline with DISM,
  injects Phase A and an `autounattend.xml`, and writes a local ISO. The output is never published.

Precedence of modification methods (spec §2.1): supported policy/CSP/PowerShell → documented
registry → UI Automation → third-party shell mods (opt-in only, flagged unsupported).

## Consequences

- Survives Windows Update because nothing patches system files. After each feature update the
  configuration is simply re-applied (drift detection is part of W1).
- Phase A alone is a complete product. Phase B is a convenience and a learning tool.
- What we distribute is code. Each user brings their ISO and license.

## Alternatives considered

- **Provisioning only.** Simpler, but loses unattended installs and the offline-servicing learning goal.
- **Prebuilt "lite" ISO** (tiny11-style). Rejected: redistribution is not permitted, and it removes servicing.
