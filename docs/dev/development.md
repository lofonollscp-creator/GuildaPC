# Developing GuildaOS

This guide is for contributors. The rules every change follows are in [`CLAUDE.md`](../../CLAUDE.md), the
specification in [`docs/spec/`](../spec/), and the decisions that override it in
[`docs/decisions/`](../decisions/).

## Set up

| Part | Toolchain | Test command |
|---|---|---|
| Everything | PowerShell 7.4+ | `pwsh ./build.ps1` (lint and all tests), `-Task Lint`, `-Task Test` |
| Provisioning, builder, release, VM tools | PowerShell, Pester 5.6+, PSScriptAnalyzer | in `build.ps1` |
| `guilda-core`, `guilda`, `guilda-mcp` | Python 3.12+ | `python -m pip install -e "src/guilda-core[dev]" -e src/guilda-cli -e src/guilda-mcp`, then `pytest`, `ruff check .` and `mypy --strict .` in each package |
| GuildaPrivSvc | .NET 10 SDK | `dotnet test --solution src/guilda-privsvc/Guilda.PrivSvc.slnx` (90 % coverage gate) |
| WinUI shell and client | .NET 10 SDK (the shell needs Windows) | `dotnet test --solution src/guilda-ui/winui/Guilda.Ui.slnx` |
| Tauri window, Explorer menu | Rust stable, Node 22 | `cargo test --workspace`; in `src/guilda-ui/tauri/app`: `npm ci && npm test` |

CI (`.github/workflows/ci.yml`) runs `build.ps1 -Task All -CI` on Ubuntu and on Windows. Anything that
changes a real system is tested in a VM first (`tools/vm/`, spec §16.7).

## Conventions

- **Language.** Code, comments and commits are in English. User documentation is in Spanish and English
  (`docs/user/es`, `docs/user/en`).
- **Licence header.** Every source file starts with an `SPDX-License-Identifier` that matches
  [`LICENSING.md`](../../LICENSING.md):
  - libraries (`guilda-core`, `guilda-mcp`, the protocol) are Apache-2.0;
  - applications, provisioning, the builder and CI are GPL-3.0-or-later.
- **PowerShell.**
  - `#Requires -Version 7.4`, `Set-StrictMode -Version Latest` and `$ErrorActionPreference = 'Stop'`.
  - `[CmdletBinding(SupportsShouldProcess)]` on anything that changes state, so `-WhatIf` works.
  - Logs go through `Write-GuildaLog`.
- **Python.** `ruff`, `mypy --strict` and pytest. No network in tests: providers are tested against recorded
  HTTP.
- **Never.** No secrets, no Windows binaries or images, no activation bypass. Never touch the protections
  on the never-list (`CLAUDE.md`, spec §3.5).
- **Decisions.** A choice with several reasonable options gets an ADR. A fact about the outside world (a
  product, an API, a price) is checked and logged in `docs/verification/` with its source.

## Dependencies

- **GitHub Actions.** Pin every action to a full commit SHA, with its version in a comment
  (`uses: owner/action@<40 hex> # vX.Y.Z`). A Pester test checks this. Dependabot proposes updates.
- **Python runtime dependencies.** After you change a `dependencies` list in a `pyproject.toml`, run
  `pwsh tools/release/Update-GuildaWheelhouseLock.ps1` (it needs `uv`). Review the diff of
  `tools/release/wheelhouse/requirements.txt` and commit it; CI fails if the lock and the pyprojects
  disagree. `-Upgrade` moves every package to its newest allowed version. See
  [ADR-0020](../decisions/0020-supply-chain.md).
- **npm and Cargo.** Commit the lock files. Dependabot proposes grouped updates weekly.
- **NuGet.** Each project has a `packages.lock.json`. In CI, restore runs in locked mode and fails with
  NU1004 or NU1403 when the lock is out of date. After you add or change a `PackageReference`, refresh the
  locks and commit them:

  ```bash
  (cd src/guilda-privsvc && dotnet restore Guilda.PrivSvc.slnx --force-evaluate)
  (cd src/guilda-ui/winui && dotnet restore Guilda.Ui.slnx --force-evaluate)
  (cd src/guilda-ui/winui && dotnet restore src/Guilda.Ui.Shell/Guilda.Ui.Shell.csproj --force-evaluate -p:EnableWindowsTargeting=true)
  ```

  Keep `RuntimeIdentifiers` the same for every project of a solution (ADR-0020).

## Versions and releases

`VERSION` is the only version a person edits. To bump it, use `Set-GuildaVersion`; Pester fails when any
package file disagrees. Releases are described in [`docs/user/en/release.md`](../user/en/release.md).

## Extending GuildaOS

- [Add a model provider](add-a-provider.md)
- [Add a tool for the assistant](add-a-tool.md)
- [Add a provisioning profile](add-a-profile.md)
