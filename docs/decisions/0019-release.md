# ADR-0019: W10: release bundle, installer, signing and `guilda update`

- **Status:** accepted (by the owner at the end of W10, 2026-12-10)
- **Date:** 2026-12-10
- **Milestone:** W10

## Context

Spec §11 asks W10 for a release candidate with signed installers, checksums, a changelog and guides.
Spec §14 adds the remaining deliverables:

- signed `Guilda.*` packages and a feed to get them from;
- user documentation in Spanish and English, a development guide, and guides to add a provider, a tool
  and a profile;
- the threat model, an SBOM and a test report;
- `ROADMAP.md`.

Until now every component was installed from a clone of the repository. The rules that still apply:

- no Windows images or binaries are published (ADR-0002);
- no secrets in the repository or in what it builds;
- the AI never changes its own service or policy (spec §8.5).

## Decisions taken with the owner (W10 kickoff)

| Topic | Decision | Why |
|---|---|---|
| Code signing | **The release workflow is ready for Azure Artifact Signing and switched off.** It signs once the repository variable `GUILDA_SIGNING` is `true` and the account exists. The owner creates the account. Until then the RC ships **unsigned, with SHA-256 checksums, an SBOM and GitHub build attestations**. | Public Trust certificates need a validated organization in the EU (or an individual in the US or Canada), and validation takes up to 30 business days. Nothing that needs the owner's identity or payment details is done from automation. |
| Installer | **One versioned zip plus `Install-GuildaOS.ps1`**, which checks the files and installs the components. | One artifact to hash, attest and sign. The same script installs, updates, repairs and removes. |
| Feed | **GitHub Releases, read by `guilda update`.** It downloads the release, checks SHA-256 and, when `gh` is installed, the attestation, shows the changelog, then runs the installer through UAC. | GitHub Releases is already where the code lives. No server of our own, and no credentials to read public releases. |
| Publishing | **Draft only.** A `v*` tag builds the bundle and creates a draft release; the owner presses Publish. | Nothing reaches users without a person looking at it. |

## Decisions taken while building

### One version, many formats (`VERSION`, `tools/release/Guilda.Release.psm1`)

- `VERSION` at the repository root is the only place a person edits: `MAJOR.MINOR.PATCH[-alpha|beta|rc.N]`.
- `Set-GuildaVersion` writes it everywhere else, in each format's own form:

  | Where | Form of `1.0.0-rc.1` |
  |---|---|
  | Python packages and their `guilda-core==` pins | `1.0.0rc1` (PEP 440) |
  | Cargo, npm, Tauri, .NET `Directory.Build.props` | `1.0.0-rc.1` (SemVer) |
  | `GuildaAI.psd1` | `ModuleVersion = '1.0.0'`, `PSData.Prerelease = 'rc1'` |
  | MSIX sparse package (Explorer menu) | `1.0.0.0` (four numbers, the label is dropped) |

- It counts the matches in every file first and writes nothing if any count is wrong.
- `Test-GuildaVersionConsistency` runs in Pester, so a version that drifts fails CI.

### The bundle (`GuildaOS-<version>-win-x64.zip`)

```
GuildaOS-1.0.0-rc.1-win-x64/
  manifest.json             version, git commit, signed, components, SHA-256 of every other file
  Install-GuildaOS.ps1      installer (also -Uninstall)
  Update-GuildaOS.ps1       the elevated half of guilda update
  Guilda.Bundle.psm1        the checks the installer runs (no repository needed)
  CHANGELOG.md, LICENSING.md, LICENSES/
  layer/                    provisioning, builder, tools/common, PSScriptAnalyzerSettings.psd1
  modules/GuildaAI/         the PowerShell module
  privsvc/                  GuildaPrivSvc (framework-dependent, win-x64)
  shell/                    the WinUI shell (x64)
  chat/                     the Tauri chat window (guilda-chat.exe)
  wheelhouse/               wheels for guilda-core, guilda, guilda-mcp and their dependencies,
                            plus python-version.txt
```

The build runs in three steps: **stage, sign, complete**. Signing changes the files, so `manifest.json`,
the zip and `SHA256SUMS` are made after signing.

### The installer (`Install-GuildaOS.ps1`)

Components:

| Component | Default | What it installs |
|---|---|---|
| `Layer` | yes | Provisioning, builder and package checker in `%ProgramFiles%\GuildaOS` (admin-only) |
| `Runtime` | yes | A Python venv in `%ProgramFiles%\GuildaOS\runtime`, then `bin\` on the machine PATH |
| `PrivSvc` | yes | GuildaPrivSvc, through the W5 installer |
| `Shell` | yes | The WinUI shell, with a Start menu shortcut |
| `Terminal` | yes | The GuildaAI module for all users |
| `Chat` | no | The Tauri chat window |
| `ClaudeCode` | no | The W7 Claude Code integration, system scope |

How it works:

- Before anything else, every file is checked against `manifest.json`, and any extra file is an error.
- For a signed release, every GuildaOS binary and script must have a valid Authenticode signature, all from
  one publisher.
- The runtime is a **venv built from the machine-wide Python** of the version the wheels were built for. pip
  runs with `--no-index --find-links wheelhouse`, so nothing is downloaded at install time. The old venv
  stays as `runtime.old` until the new one works.
- A Python installed per user is refused, because a service and other users would run it.
- **Upgrade path (hardening).** `Test-GuildaUpgradePath` refuses three cases:
  - a downgrade, unless `-AllowDowngrade` is given;
  - an unsigned release over a signed one;
  - a release from a different publisher than the one recorded in `install.json`.

  The unsigned RC can move to the first signed release.
- `install.json` records the version, commit, components, whether the release was signed, and the publisher.
- `-Uninstall` removes the programs and keeps user data: settings, history, the journal, the audit log, the
  overlay and the local package repository.

### `guilda update` (`guilda_core/update.py`)

- It reads `https://api.github.com/repos/<repo>/releases`. The repository comes from `update.repo` in
  `core.toml`.
- It skips drafts and releases without the zip and `SHA256SUMS`. Pre-releases are offered only when
  `update.prerelease` is set or the installed version is itself a pre-release.
- Only `https` to api.github.com, github.com, objects.githubusercontent.com and
  release-assets.githubusercontent.com is allowed, **on every redirect**. A download is capped at 1 GiB.
- The zip must match `SHA256SUMS`. If `gh` is installed, `gh attestation verify` checks the build
  attestation. With `update.require_attestation = true`, an update that cannot be checked is refused.
- A copy that `Install-GuildaOS.ps1` did not install (a developer checkout) is never changed. The command
  says so and stops.

### The elevated step and TOCTOU (`Update-GuildaOS.ps1`)

The zip is downloaded into the user's `%LOCALAPPDATA%`, which any process of that user can change after the
check. So the user's process does not install anything. It starts the installed
`%ProgramFiles%\GuildaOS\Update-GuildaOS.ps1` through UAC, passing the zip path, the expected SHA-256 and
the version. That script:

1. copies the zip into `%ProgramData%\GuildaOS\updates`, with a protected ACL for SYSTEM and Administrators
   only;
2. hashes the copy and refuses any difference;
3. unpacks it there, refusing paths that leave the folder;
4. checks the bundle against its manifest and the version;
5. runs that bundle's installer for the components already installed, so the upgrade-path rules apply.

`-Components` is a comma-separated string, because `pwsh -File` cannot pass arrays. A pattern checks it.

### The release workflow (`.github/workflows/release.yml`)

- It runs on `windows-2025`, in the GitHub environment `release`. The owner can add required reviewers
  there.
- It checks that the tag matches `VERSION`, then runs the whole test suite.
- It builds the components and stages the bundle. With `GUILDA_SIGNING` set, it then:
  - signs in to Azure with **OIDC**, so no client secret is stored;
  - signs `exe`, `dll`, `ps1` and `psm1` with `azure/artifact-signing-action@v2`, timestamped by
    `http://timestamp.acs.microsoft.com`;
  - checks every signature.
- It completes the bundle and makes a CycloneDX SBOM with `anchore/sbom-action` (Syft).
- It attests the zip's build provenance and the SBOM (`actions/attest-*@v4`).
- On a tag, it creates a **draft** release with the zip, `SHA256SUMS` and the SBOM.

### The Explorer menu is not in the bundle

The sparse MSIX package needs a trusted signature. Without one, the only way to install it is the VM-only
test certificate from W6b, which must not reach a real PC. It joins the bundle when releases are signed.

## Accepted risks

1. **The RC is not code-signed.** SmartScreen warns, and a user who skips the checksum check gets no
   protection from the hash alone. Mitigation:
   - `SHA256SUMS` and GitHub build attestations;
   - `guilda update` checks both;
   - the installer prints how to check them by hand.

   Signed releases need the owner's Artifact Signing account. SmartScreen reputation then builds up per file,
   since there is no EV certificate.
2. *(Mitigated by [ADR-0020](0020-supply-chain.md): the wheelhouse now comes from a hash lock.)*
   **The wheelhouse is built in CI from PyPI without a hash-locked requirements file.** The SBOM records
   exactly what went in, and the install itself downloads nothing. A hash-locked lock file is on the
   ROADMAP.
3. *(Mitigated by [ADR-0020](0020-supply-chain.md): actions are pinned by commit SHA, with Dependabot.)*
   **Actions are pinned by major tag, not by commit SHA.** Third-party actions (`anchore`, `azure`) run in
   the job that holds `contents: write` and the OIDC token. Pinning to SHAs is on the ROADMAP; Dependabot
   would keep them current.
4. **The attestation is checked only when `gh` is installed**, unless the user sets
   `update.require_attestation`.

## Checks left for the VM (⏳)

- A tag on a fork or a test repository builds the bundle on `windows-2025` and creates a draft release.
- In a clean VM, the bundle installs with the defaults, then with `-Component Chat, ClaudeCode`. `guilda`,
  the shell, Ctrl+G and the service work, and `-Uninstall` leaves the user data.
- `guilda update` from rc.1 to a test rc.2: the UAC prompt, the copy in `ProgramData\GuildaOS\updates`, and
  the upgrade. A zip changed between the check and the prompt is refused.
- After the owner's account exists: a signed build passes `Test-GuildaBundleSignature` and
  `Get-AuthenticodeSignature` shows a timestamp.

## Consequences

- GuildaOS can be installed without a clone or a toolchain, and updated with one command.
- Every release can be checked: the hash, the provenance (which workflow and commit built it), and the
  SBOM. Once signed, an installation can only move to releases from the same publisher.
- The version is edited in one place. CI catches a drift.

## Alternatives considered

- **An MSI or MSIX for everything:** more work for a release candidate. MSIX would still need a trusted
  signature, and the service and machine policies fit an elevated script better. Kept in mind for 1.x.
- **winget as the feed:** a winget manifest needs a stable, publicly downloadable installer and goes
  through review. It comes after the first signed release.
- **Python embedded in the bundle:** the dev profile already installs Python 3.14 for all users. A venv
  keeps one Python to patch, through winget.
- **Self-hosted feed:** a server to run and secure, for no gain over GitHub Releases.

## Amendment (2026-12-25): tags from version bumps on claude/** branches

The AI's cloud sessions cannot push tags or create refs through the API. At the owner's request, a version
bump pushed to a `claude/**` branch now runs the release workflow, which, after the tests and the build,
creates `vVERSION` on the pushed commit with `GITHUB_TOKEN` and drafts the release. It never moves an
existing tag and never replaces an existing release. Publishing stays a manual step by the owner, and the
`release` environment's reviewers (if set) still approve the job.
