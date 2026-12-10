# ADR-0020: Supply chain: actions pinned by SHA, Dependabot with a cooldown, a hash-locked wheelhouse

- **Status:** accepted (by the owner, 2026-12-10)
- **Date:** 2026-12-10
- **Milestone:** after W10 (owner's choice at the W10 close)

## Context

ADR-0019 accepted two supply-chain risks for 1.0.0-rc.1:

1. **Actions were pinned by major tag.** A moved or hijacked tag of a third-party action
   (`anchore/sbom-action`, `azure/*`) would run in the release job. That job holds `contents: write`, the
   OIDC token for Azure and the attestation permissions.
2. **The wheelhouse was resolved from PyPI at build time** without hashes, so a new or replaced file
   on PyPI went straight into the bundle.

npm (`package-lock.json` with `integrity`, `npm ci`) and Cargo (`Cargo.lock` with checksums,
`--locked`) were already locked by content. NuGet direct references had exact versions, but there was no
`packages.lock.json`, so restore chose the transitive versions. They are now locked too (below).

## Decisions

### Actions pinned by full commit SHA

- Every `uses:` in `ci.yml` and `release.yml` names a 40-character commit with the release tag in a
  comment, for example `actions/checkout@11d5960a… # v4.4.0`.
- Each pin is the commit of the newest release in the major we used. It was resolved with
  `git ls-remote` against the action's repository, through the annotated tag's target commit.
- `anchore/sbom-action`'s `v0` tag pointed at v0.24.0, so we pin v0.24.4, the newest.
- A Pester test fails on any `uses:` that is not pinned this way.

### NuGet lock files (added after acceptance, at the owner's request)

- Both `Directory.Build.props` files set `RestorePackagesWithLockFile`. Each of the six projects commits a
  `packages.lock.json` with the resolved version and content hash of every package, direct and transitive.
- `RestoreLockedMode` is on when `CI` is `true`, which GitHub Actions sets. CI and the release workflow then
  refuse to restore anything the lock does not list.
- **Runtime identifiers.** The release publishes with `-r win-x64`, and restore passes that runtime to every
  referenced project. Locked mode compares the set of runtimes with the lock (error NU1004). So every
  project lists the same `RuntimeIdentifiers`: `win-x64` for GuildaPrivSvc, and `win-x64;win-arm64` for the
  WinUI solution. Builds without `-r` stay portable.
- **The shell's default runtime.** The self-contained WinUI shell would otherwise take the host's runtime
  when none is given, for example `linux-x64` on a Linux restore such as Dependabot's. That lock would fail
  on Windows. Its `RuntimeIdentifier` now defaults to `win-x64`, or `win-arm64` for `Platform=ARM64`. A
  restore on any host writes the same lock.
- **Checked on Linux:** `--force-evaluate` twice gives identical locks. Locked restore passes for both test
  solutions, and for both published projects with `RuntimeIdentifier=win-x64`. The shell lock is the same
  with no Platform, with x64, with ARM64 and with an explicit `win-x64`.
- A Pester test checks the props, and checks that every project has a lock with `win-x64` and no host
  runtime.

### Dependabot (`.github/dependabot.yml`)

- **Ecosystems:** github-actions, npm (the Tauri front end), cargo (the Tauri and Explorer workspaces) and
  NuGet (GuildaPrivSvc and the WinUI solution).
- **Schedule:** weekly, with one grouped pull request per ecosystem.
- **Major versions** are not grouped for npm, Cargo and NuGet, so each gets its own pull request and
  review.
- **Cooldown:** a new version is proposed only after 7 days, or 14 for a major. A hijacked release is
  usually found and pulled within days. The cooldown applies to version updates only. Security updates
  are not delayed (GitHub's options reference).
- **No pip version updates.** Dependabot resolves on Linux, and our lock targets Windows: on Linux it
  would drop `pywin32` and `pywin32-ctypes` and add `SecretStorage`. The lock is named
  `requirements.txt` so that the dependency graph reads it, and security alerts cover it.
- Dependabot's pull requests go through the same CI, and a person merges them.

### A hash-locked wheelhouse

- `tools/release/wheelhouse/requirements.in` names our three packages.
  `tools/release/Update-GuildaWheelhouseLock.ps1` runs
  `uv pip compile --python-platform x86_64-pc-windows-msvc --python-version 3.14 --generate-hashes`.
  The lock is written to `requirements.txt` with a `# target: cpython 3.14 win_amd64` header. Our own
  packages are left out, since they are built from the source.
- 1.0.0-rc.1 locks 57 packages, with the SHA-256 of every file PyPI has for each pinned version.
- `Build-GuildaRelease.ps1`:
  1. runs `check_wheelhouse_lock.py`;
  2. refuses a Python that differs from the lock's target;
  3. builds the wheelhouse with `pip wheel --require-hashes --only-binary :all: --no-deps -r requirements.txt`,
     then our three packages with `--no-deps`.

  So pip accepts only files whose hash is in the lock, and it builds no third-party source: no `setup.py`
  from PyPI runs on the release runner.
- `check_wheelhouse_lock.py` checks four things:
  - every line is pinned with `==` and has a hash;
  - every direct dependency in the three `pyproject.toml` files is in the lock;
  - each locked version falls within the pyproject's range;
  - the target header is there.

  Pester runs it, so a pyproject change without a new lock fails CI.
- Install time is unchanged. `Install-GuildaOS.ps1` installs with `--no-index` from the wheelhouse,
  whose files are listed with their hashes in `manifest.json`.

## Checked

- Every locked package has a binary wheel for CPython 3.14 on Windows x64: pure Python, `cp314` or
  `abi3`. All 57 were downloaded with `pip download --require-hashes --only-binary :all: --platform
  win_amd64 --python-version 3.14`, and every hash matched.
- Regenerating the lock without `-Upgrade` gives the same file.
- The Dependabot keys, their values and the cooldown rules come from GitHub's options reference, read from
  the `github/docs` repository ([verification log](../verification/2026-12-supply-chain.md)).

## Residual risks

1. **Build back end of our own packages.** Building our three wheels downloads `setuptools` into an
   isolated build environment, without a hash. It runs only on our source and produces only our code, but
   a hijacked `setuptools` could change those wheels. The SBOM and the provenance attestation record the
   build. Pinning build dependencies is on the ROADMAP.
2. **Tooling outside the bundle.** CI installs pytest, ruff, mypy, Pester and PSScriptAnalyzer without
   hashes. They run tests and are not shipped. A compromised test tool could still interfere with the
   release job's runner.
3. **The SHA pins are only as good as the review of each Dependabot update.** The cooldown buys time;
   it does not replace reading the changelog.
4. **NuGet locks on Windows.** The locks are written and checked on Linux. The Windows CI job and the first
   release build check them on Windows; a difference shows up there as NU1004.
5. **Lock refreshes are manual.** A security alert tells us when one is needed. A scheduled audit of the
   lock with `pip-audit` would make this proactive (ROADMAP).

## Consequences

- A release is built only from action code and Python files whose hashes are in the repository.
  Changing either needs a commit, which CI checks and a person reviews.
- Updates arrive as grouped weekly pull requests, at least 7 days after release.
- A new Python dependency means running `Update-GuildaWheelhouseLock.ps1` and committing the lock. The
  developer guide says so.

## Alternatives considered

- **Pinning actions by tag with an immutable-actions policy:** this relies on the action's owner having
  turned on immutable releases. A SHA does not.
- **pip-compile and Dependabot pip updates:** they would resolve for the platform Dependabot runs on, not
  for Windows.
- **Vendoring the wheels into the repository:** that would put binaries in git, which the repository
  keeps out on purpose. A hash lock gives the same integrity.
