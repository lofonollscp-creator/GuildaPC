# Changelog

All notable changes to GuildaOS (Windows 11 edition). The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/). Each release section is also the text of its GitHub release.

## [Unreleased]

## [1.0.0-rc.4] - 2026-12-25

Fourth release candidate: PC tools for security, backups, app updates, several PCs, network and local AI,
and the shell's PC panel (W12).

### Added

- **PC tools** (W12, [ADR-0023](docs/decisions/0023-pc-tools.md), [guide](docs/user/en/pc-tools.md)):
  - `guilda security`: a read-only audit of antivirus, firewall, BitLocker, Secure Boot, TPM, memory
    integrity, UAC, SmartScreen, administrators, Remote Desktop, SMB 1.0, guest and updates;
  - `guilda backup set|run|restore|status`: robocopy to a drive or network folder, never deleting at the
    destination, checked after copying; restores never overwrite; `guilda health` shows the backup age;
  - `guilda apps list|update|hold|release|setup`: winget updates with a hold list;
  - `guilda schedule on|off` and `guilda check --notify`: a weekly check that only notifies;
  - `guilda report` and `guilda fleet`: one JSON per PC and a script-free HTML page for several PCs;
  - `guilda net ping|dns`: latency, jitter and loss; DNS over HTTPS with undo, refused on domain PCs;
  - `guilda ai` and `guilda ai use MODEL [--default]`: which Ollama models fit the GPU or RAM, and use one.
- A **PC** panel in the shell: health report, startup app switches and the game session button.
- Assistant tools `security_audit`, `backup_status`, `backup_run` (asks first), `app_updates`,
  `network_test` and `local_ai_advice`, also in the MCP server.

### Changed

- `config.set_string` edits dotted tables such as `providers.ollama`.

## [1.0.0-rc.3] - 2026-12-13

Third release candidate: performance tools and business and gaming profiles (W11).

### Added

- **Performance tools** (W11, [ADR-0022](docs/decisions/0022-performance-and-roles.md),
  [guide](docs/user/en/performance.md)), from the `guilda` CLI, the assistant or
  `provisioning/performance/Invoke-GuildaPerformance.ps1`:
  - `guilda health`: a read-only report of boot time, startup apps, memory, disks, stability, crashes,
    power and updates, with advice;
  - `guilda startup`: turn startup apps off and on as Settings does, with a journal and `undo`;
  - `guilda gamemode on|off`: High performance plan when the PC has it, OneDrive paused, chosen apps asked
    to close; `off` restores them;
  - `guilda bench`: frame times with PresentMon (pinned version, hash and signer), 1 % and 0.1 % lows,
    compared with the previous run;
  - `guilda gaming`: read-only hardware advice (driver age, the maker's app, hybrid graphics, memory
    channels, power source, VBS explained).
- Assistant tools `pc_health`, `startup_apps`, `startup_app_set`, `game_session`, `game_session_status`
  and `gaming_advice` (also in the MCP server). The two that change something ask first.
- Profiles `business` (standard + Teams, feature updates 30 days later), `gaming` (lite + Steam) and
  `maintenance` (Storage Sense by policy, now in lite, standard and full). The first sign-in menu offers
  six profiles.
- `provisioning/local/Export-GuildaMachineProfile.ps1`: turns a PC's `winget export` into a local
  package to set up other PCs the same way.

## [1.0.0-rc.2] - 2026-12-11

Second release candidate. The rc.1 tag did not produce a release: the WinUI shell failed to publish.

### Added

- **Profile chosen at the first sign-in.** The final ISO no longer applies `full` to every PC: a menu at
  the desktop checks the hardware, suggests a profile and applies the one chosen (`New-GuildaFinalIso.ps1
  -Profile ask`, the default; a fixed `-Profile` still works). New `lite` (base + essentials) and
  `standard` (lite + web + office) profiles for PCs with 8 GB ([ADR-0021](docs/decisions/0021-release-in-iso.md)
  amendment, [compatibility](docs/user/en/compatibility.md)).
- `provisioning/hardware/Test-GuildaHardware.ps1`: a read-only check of a PC against Windows 11 and the
  GuildaOS minimum (8 GB, 4 cores, 128 GB). It reports the TPM, Secure Boot and its 2023 certificate,
  virtualization, Intel VMD/RST disk controllers, Wi-Fi-only PCs, a Home firmware licence and BitLocker,
  and suggests a profile and the memory of a test VM.
- The builder can put a GuildaOS release in the ISO (`-ReleaseBundlePath`, `-PythonInstallerPath`,
  `-BundleComponent`). It checks the release, then installs Python and GuildaOS at the first sign-in,
  before the profile ([ADR-0021](docs/decisions/0021-release-in-iso.md),
  [guide](docs/user/en/final-iso.md)).
- `builder/New-GuildaFinalIso.ps1`: the final ISO in one command. It downloads the release (or a
  workflow run's artifact), checks its attestation, downloads PowerShell 7 and Python, and runs the builder.
- A manual guide to test the ISO in VMware Workstation Pro ([guide](docs/user/en/vmware-vm.md), ADR-0006
  amendment).
- `New-GuildaTestVM -NestedVirtualization`, so the dev and full profiles' Hyper-V and WSL2 work in the
  test VM.

### Fixed

- The WinUI shell publishes again for the release (CsWinRT1032 on the tray menu, CA2027 on the daemon
  stop). CI now runs the release build on every push, unsigned, so a tag does not meet these first.
- The guides gave the test VM 16 GB, which a 16 GB PC cannot host: the VM now gets half the host's memory.

### Security

- GitHub Actions are pinned by commit SHA. Dependabot updates actions, npm, Cargo and NuGet weekly, with
  a 7-day cooldown ([ADR-0020](docs/decisions/0020-supply-chain.md)).
- The runtime's Python dependencies are hash-locked for Windows
  (`tools/release/wheelhouse/requirements.txt`). The release installs only binary wheels whose hashes are
  in the lock.
- NuGet dependencies, transitive ones included, are locked in `packages.lock.json` per project. CI and the
  release restore in locked mode, for `win-x64` too.

## [1.0.0-rc.1] - 2026-12-10

First release candidate. It is a **layer over your own official Windows 11**; it contains no Windows
image or binary. Test it in a VM first.

### Added

- **Provisioning (W1–W2).** `Invoke-GuildaProvision.ps1` with the `base`, `essentials`, `web`, `office`,
  `dev`, `full` and `pentest` profiles. Runs are idempotent, previewed with `-WhatIf`, journalled and
  undone with `-Undo`. Software comes from winget with pinned ids.
- **ISO builder (W3).** `builder/New-GuildaIso.ps1` applies the layer to **your** official ISO, checked
  against its published hash. Updates are hash- and signature-checked, the Secure Boot boot manager is
  left untouched, and the ISO is never distributed.
- **The assistant (W4).** `guilda-core` and the `guilda` command, with Claude, OpenAI, Mistral, Gemini,
  OpenRouter, Ollama and OpenAI-compatible providers. Keys go to Credential Manager. Tools have risk
  tiers, and changes can be undone.
- **GuildaPrivSvc (W5).** A privileged service with a typed API, two approvals, a restore point and a
  hash-chained audit log. Every change is undoable.
- **User interface (W6, W6b).** The tray and Ctrl+Alt+Space, a WinUI 3 chat window, a Tauri chat window,
  the GuildaAI PowerShell module (Ctrl+G), and attachments.
- **Claude Code (W7).** `guilda-mcp`, a system `CLAUDE.md` and skills.
- **Pentest (W8).** The `pentest` profile with a legal notice, a `tools.toml` installer, an isolated
  Hyper-V lab and `guilda scope`.
- **Self-modification (W9).** Local packages in a git repository the assistant edits through typed tools,
  an overlay that updates never overwrite, and local ISO rebuilds by GuildaPrivSvc.
- **Release (W10).**
  - One version for every component (`VERSION`).
  - A release bundle with `manifest.json`, SHA-256 checksums, an SBOM and GitHub build attestations.
  - The `Install-GuildaOS.ps1` installer.
  - `guilda update`, which uses GitHub Releases as its feed.
  - Install and release guides (es/en), a developer guide with "add a provider / a tool / a profile",
    a test report and `ROADMAP.md`.

### Security

- Defender, the firewall, UAC, SmartScreen, BitLocker, Secure Boot, VBS/HVCI, boot, SAM/LSA, disks and
  credentials are never changed by automation.
- Updates are verified twice: by `guilda update` (https to GitHub hosts only, `SHA256SUMS`, optional
  attestation), then by the elevated updater on its own admin-only copy. The installer refuses
  downgrades, and once a signed release is installed, unsigned releases or another publisher.
- See [`docs/security/threat-model.md`](docs/security/threat-model.md).

### Known limitations

- **Binaries are not code-signed yet.** The release workflow signs with Microsoft Artifact Signing once
  an account is validated. Until then, check the SHA-256 and the build attestation
  ([ADR-0019](docs/decisions/0019-release.md)). SmartScreen will warn.
- **The Explorer menu is not in the bundle.** It needs a signed package; a VM-only test certificate
  script remains.
- **Most features still wait for their VM checks.** See `docs/verification/`.

[Unreleased]: https://github.com/lofonollscp-creator/GuildaPC/compare/v1.0.0-rc.4...HEAD
[1.0.0-rc.4]: https://github.com/lofonollscp-creator/GuildaPC/releases/tag/v1.0.0-rc.4
[1.0.0-rc.3]: https://github.com/lofonollscp-creator/GuildaPC/releases/tag/v1.0.0-rc.3
[1.0.0-rc.2]: https://github.com/lofonollscp-creator/GuildaPC/releases/tag/v1.0.0-rc.2
[1.0.0-rc.1]: https://github.com/lofonollscp-creator/GuildaPC/releases/tag/v1.0.0-rc.1
