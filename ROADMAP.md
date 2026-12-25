# GuildaOS roadmap (after 1.0.0-rc.1)

What is planned after the first release candidate, roughly in order. Decisions are in
[`docs/decisions/`](docs/decisions/), and each item gets its own ADR when it starts.

## Before 1.0.0

- **Every ⏳ check in a VM**, W0 to W12, following the promotion path in spec §16.7. Each ADR lists its own
  checks.
- **Signed releases.**
  - The owner creates the Azure Artifact Signing account ([guide](docs/user/en/release.md#4-code-signing-with-azure-artifact-signing-once)).
  - Set `GUILDA_SIGNING`, then sign rc.2.
  - Add the Explorer menu's sparse package to the bundle, signed with the same certificate (ADR-0015, ADR-0019).
- **Supply chain, next steps** (the first steps are done in [ADR-0020](docs/decisions/0020-supply-chain.md):
  SHA-pinned actions, Dependabot with a cooldown, a hash-locked wheelhouse and NuGet lock files).
  - Hash-pin the build back end of our own wheels (`setuptools`) and the CI test tools.
  - A scheduled `pip-audit` of `tools/release/wheelhouse/requirements.txt`.
- **Translate the UI.** The WinUI shell, the Tauri window and the installer are in English only; add
  Spanish.

## 1.x

- **Python install manager.** Python's full installer is deprecated since 3.14 and is not produced from
  3.16. Move the final ISO's Python step to the install manager before then (ADR-0021).

- **ARM64** (spec §15.10): build the bundle for `win-arm64` and test the builder on ARM64 ISOs.
- **More profiles**, for example education, design and audio (`business` and `gaming` came in W11).
- **Performance, next steps** (W11, ADR-0022; the weekly notice and the shell panel came in W12): the
  Xbox app in `gaming` once its Store id is checked; `guilda bench` in the shell.
- **PC tools, next steps** (W12, ADR-0023): backup and security pages in the shell panel; Spanish text in
  the panel; versioned backups (keep N earlier copies) for drives with room.
- **A skill store** for Claude Code and GuildaOS: skills checked like local packages (W9), from a source
  you choose.
- **Settings sync** between PCs: `core.toml`, local packages and profile choices, through a git remote you
  own, never through a GuildaOS server.
- **winget manifest** for GuildaOS once releases are signed. An MSI or MSIX for the service and the shell
  could come with it.
- **AI-assisted override conflicts** (spec §8.8). Today the diff after an update is shown and nothing more
  happens; the assistant could propose the edit, which you would still approve.
- **The shell shows `build.json`** and the override diffs of local packages (W9).

## Not planned

These stay out of GuildaOS, whatever the version:

- activation bypasses and license patches;
- turning off Defender, the firewall, UAC, SmartScreen, BitLocker, Secure Boot or VBS/HVCI;
- publishing Windows images.

See `CLAUDE.md` and spec §3.5.
