# ADR-0005: Code licensing — mixed Apache-2.0 / GPL-3.0-or-later

- **Status:** accepted (owner choice, 2026-12-10)
- **Date:** 2026-12-10
- **Milestone:** W0

## Decision

- **Apache-2.0** for reusable libraries: `guilda-core` (including providers and the UI protocol
  schema), `guilda-mcp` and `tools/common/`. Maximises reuse (Linux edition, third parties) and
  includes a patent grant.
- **GPL-3.0-or-later** for applications and system integration: `guilda-privsvc`, both UIs,
  `guilda-cli`, `provisioning/`, `builder/`, VM tooling, build scripts, `learning/`. Derivatives
  of the "product" stay open.
- **CC-BY-4.0** for documentation in `docs/` (decided here as a trivial default).

The table in [`LICENSING.md`](../../LICENSING.md) is authoritative. Every file carries an
`SPDX-License-Identifier` header, and CI will check it (W10, REUSE-style lint).

## Consequences

- Apache-2.0 components must never depend on GPL components (one-way compatibility).
  Enforced by review and, from W4, an import check in CI.
- Contributions are accepted under the license of the component they touch (inbound = outbound).
