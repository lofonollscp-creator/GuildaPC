# ADR-0002: Windows edition, licenses and ISOs

- **Status:** accepted (owner choice, 2026-12-10)
- **Date:** 2026-12-10
- **Milestone:** W0

## Context

The spec proposes Windows 11 Pro. The project is academic, personal and non-commercial (spec §16),
and aims at both VMs and a physical PC.

Verified 2026-12 (see `docs/verification/2026-12-w0.md`):

- The current annual release is **Windows 11, version 26H2**. 25H2 and 24H2 still receive
  monthly updates. **26H1** is special: it ships only on Snapdragon X2 devices and is not offered
  through Windows Update, so it is out of scope for this x64 project.
- Microsoft's Evaluation Center offers a time-limited Windows 11 Enterprise evaluation ISO.

## Decision

| Target | Edition | Media | License |
|---|---|---|---|
| Physical PC | **Windows 11 Pro**, current GA release (26H2 at the time of writing) | Official ISO from microsoft.com (Media Creation Tool or direct ISO) | Owner's own digital license or legitimate key |
| Test VMs | **Windows 11 Enterprise Evaluation** | Official ISO from the Microsoft Evaluation Center | Evaluation (time-limited). VMs are rebuilt from the clean baseline when it expires |

Rules:

- The builder and VM scripts must work with **both** ISOs. Edition-specific differences (Enterprise
  has extra policies; Pro is what the PC runs) are kept as profile parameters, and the final W3
  acceptance run must use the **Pro** ISO.
- Expected hashes come from Microsoft's download pages and are stored in
  `builder/manifests/iso-hashes.json`. A hash mismatch stops every tool.
- **Never**: activators, unofficial KMS, license-check patches, or redistribution of any Windows
  image (modified or not). ISO, WIM, ESD, VHDX and QCOW2 files are git-ignored.
- Third-party products (Docker Desktop, Visual Studio, JetBrains, Burp Pro) keep their own license
  terms. Defaults pick free-for-this-use options (see ADR-0008).

## Consequences

- VM and PC differ slightly in edition: tests note edition-specific behaviour explicitly.
- If the use ever becomes commercial or corporate, this ADR and spec §13 must be revisited,
  with legal advice.

## Alternatives considered

- **Pro everywhere.** Needs a second license for the VMs, or running them unactivated.
- **Enterprise / IoT LTSC.** Needs volume licensing, which the owner does not have.
