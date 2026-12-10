# Test report — GuildaOS 1.0.0-rc.1

- **Date:** 2026-12-10
- **Scope:** every automated test in the repository, at the W10 closing commit, plus the CI runs on
  Ubuntu 24.04 and Windows Server 2025 (`.github/workflows/ci.yml`).
- **Not covered here:** the checks that need a Windows 11 VM or a real PC. Each ADR and each
  [verification log](../verification/) lists them, marked ⏳. The release candidate must pass them before
  1.0.0 (spec §16.7, [ROADMAP](../../ROADMAP.md)).

## Automated results (local run, Linux)

| Suite | What it covers | Result |
|---|---|---|
| Pester (`tests/unit`) | Provisioning engine and profiles, software, unattend, branding, ISO builder stages (fake DISM), GuildaPrivSvc installer, Explorer menu script, Claude Code setup, pentest installer and lab, local packages and the AST scan, test VMs, release bundle, installer and upgrade path, version consistency, GuildaAI module | **486 passed**, 0 failed |
| pytest `guilda-core` | Providers (recorded HTTP), tools and policy tiers, undo, config, credentials, protocol v1.1 conformance vectors, daemon, attachments, GuildaPrivSvc client, scope, local repository (git), `guilda update` | **210 passed**, 4 skipped here: DPAPI and named pipes (Windows only), one POSIX permission test (the session runs as root), one that needs pwsh on the PATH; CI runs them where they apply |
| pytest `guilda` CLI | Commands, including `ui`, `scope`, `local` and `update` | **23 passed** |
| pytest `guilda-mcp` | MCP tools, the same policy, and no always-ask tools | **12 passed** |
| ruff and `mypy --strict` | All three Python packages | clean |
| xUnit GuildaPrivSvc | Protocol, validation, plan hashes, journal and undo, audit chain, overlay and ISO build operations, fuzzing | **298 passed**, coverage gate 90 % |
| xUnit UI client | Client library, view models, core process supervision | **58 passed**, coverage gate 90 % |
| Shell tests | `tools/vm/qemu` script (`--dry-run`) | passed |
| Rust and Svelte (Tauri window, Explorer menu) | `cargo fmt`, `clippy -D warnings`, `cargo test`; svelte-check, Vitest with coverage | run by CI (the toolchains for the GUI crates are not in this session); the lock files were checked with `cargo metadata --locked` and `npm ci --dry-run` after the version bump |
| PSScriptAnalyzer | All PowerShell, with `PSScriptAnalyzerSettings.psd1` | run by CI |

## Security tests

The [threat model](threat-model.md) gives each threat the test that covers it. Some highlights:

- **Policy and tiers.** T2 tools exist only when the service answers. T3 is refused. Always-ask tools are
  never offered over MCP.
- **Input handling.**
  - Tool input is checked against its schema before anything runs.
  - Untrusted text cannot close its label.
  - Paths, links and secrets are refused.
  - Protocol frames above 1 MiB are refused.
- **GuildaPrivSvc.**
  - The pipe DACL, plan-hash binding and double approval.
  - Never-list settings are refused.
  - The audit chain detects tampering.
  - Fuzzing of the request parser.
- **Self-modification.**
  - The AST scan refuses forbidden commands.
  - Git hooks never run.
  - Package files are bound to their hashes.
  - The overlay has an admin-only ACL.
- **Release.**
  - The bundle is checked: changed, missing and extra files, bad paths and links.
  - The signature check refuses invalid or mixed publishers.
  - `Test-GuildaUpgradePath` refuses downgrades, unsigned releases after signed ones, and publisher changes.
  - `guilda update` accepts only https to allowed hosts, on every redirect, and rejects a wrong SHA-256 or
    a failed attestation.

## Known gaps

- Everything marked ⏳ in the verification logs W0–W10 still needs a VM, starting with the end-to-end
  install of this release candidate and `guilda update` to a later RC.
- The release candidate is not code-signed. Signing waits for the owner's Azure Artifact Signing account
  (ADR-0019).
- No penetration test of GuildaOS itself has been done. A review on the isolated lab (W8) is a good
  candidate before 1.0.0.
