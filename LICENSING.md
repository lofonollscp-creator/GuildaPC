# Licensing / Licencias

GuildaOS (Windows edition) uses a **mixed license** model, decided in
[ADR-0005](docs/decisions/0005-code-licensing.md).

| Component | Path | License (SPDX) |
|---|---|---|
| AI core and providers | `src/guilda-core/` | `Apache-2.0` |
| MCP server | `src/guilda-mcp/` | `Apache-2.0` |
| Shared PowerShell helpers | `tools/common/` | `Apache-2.0` |
| Privileged service | `src/guilda-privsvc/` | `GPL-3.0-or-later` |
| UIs (WinUI 3 and Tauri 2) | `src/guilda-ui/` | `GPL-3.0-or-later` |
| CLI and PowerShell module | `src/guilda-cli/`, `src/guilda-pwsh/` | `GPL-3.0-or-later` |
| Provisioning layer | `provisioning/` | `GPL-3.0-or-later` |
| ISO builder | `builder/` | `GPL-3.0-or-later` |
| Test VM tooling, software tooling, build scripts, CI | `tools/vm/`, `tools/software/`, `build.ps1`, `.github/` | `GPL-3.0-or-later` |
| Learning metrics scripts | `learning/` | `GPL-3.0-or-later` |
| Documentation | `docs/` | `CC-BY-4.0` |

Rules:

- Every source file starts with an `SPDX-License-Identifier` header that matches this table.
- Full license texts are in [`LICENSES/`](LICENSES/).
- Apache-2.0 code may be used by GPL-3.0 code, but not the other way round. Libraries
  under `Apache-2.0` must never import GPL code.
- Third-party software installed by the profiles keeps its own license. A
  `THIRD_PARTY_LICENSES` file and an SBOM are generated per build (milestone W10).
- **No Windows binaries or images are distributed.** See ADR-0002.
