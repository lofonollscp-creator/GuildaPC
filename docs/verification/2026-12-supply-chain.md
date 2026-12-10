# ⚠️ Verification log — supply chain (2026-12-10, after W10)

Status: ✅ verified · 🟡 partially verified · ⏳ to check in CI or later · ⛔ could not check here.

| Item | Finding | Status | Where |
|---|---|---|---|
| Action pins | Each tag was resolved to its commit with `git ls-remote --tags` on the action's repository, using the peeled `^{}` commit for annotated tags. | ✅ (2026-12-10) · ⏳ CI runs with the pins | `ci.yml`, `release.yml` |
| Pinned versions | checkout v4.4.0, setup-python v5.6.0, setup-dotnet v4.3.1, setup-node v4.4.0, cache v4.3.0, upload-artifact v4.6.2, attest-build-provenance v4.2.2, attest-sbom v4.1.0, sbom-action v0.24.4, artifact-signing-action v2.0.0, login v3.1.0. Each is the newest release in the major we already used. | ✅ | same |
| `anchore/sbom-action` `v0` | `v0` and `latest` point at the v0.24.0 commit; v0.24.4 is newer. We pin v0.24.4. | ✅ | `release.yml` |
| Dependabot `directories`, `cooldown`, `groups` | `directories` takes a list and supports globs. `cooldown` takes `default-days`, `semver-major-days`, `semver-minor-days`, `semver-patch-days`, `include` and `exclude`. It applies to version updates only, and **not to security updates**. github-actions supports `default-days` only; npm, Cargo, NuGet and pip support all of them. `groups` takes `patterns` and `update-types` (`minor`, `patch`, `major`). The ecosystem values are `github-actions`, `npm`, `cargo`, `nuget`, `pip` and `uv`. | ✅ (`github/docs` repository, `content/code-security/reference/supply-chain-security/dependabot-options-reference.md`, cloned 2026-12-10; docs.github.com itself is blocked from this session) | `.github/dependabot.yml` |
| Dependency graph and our lock | The dependency graph reads pip manifests named `requirements.txt` and `pipfile.lock`, so the lock is called `requirements.txt`. | ✅ (same repository, `dependency-graph-supported-package-ecosystems.md`) · ⏳ the lock shows in the repository's dependency graph | `tools/release/wheelhouse/` |
| Dependabot updating SHA-pinned actions | Not confirmed from the docs: the page read does not say whether the `# vX.Y.Z` comment is updated. | ⏳ the first Dependabot pull request for actions | — |
| Windows wheels for every locked package | `pip download --no-deps --require-hashes --only-binary :all: --platform win_amd64 --python-version 3.14 --implementation cp --abi cp314` got all 57 files, and every hash matched. Binary wheels: cffi, charset-normalizer, cryptography (abi3), jiter, pydantic-core, pywin32, rpds-py, websockets; the rest are pure Python. | ✅ | `requirements.txt` |
| Platform-specific dependencies | The Windows resolution includes `pywin32` (for mcp) and `pywin32-ctypes` (for keyring), and leaves out keyring's Linux-only `SecretStorage`. Without `--no-deps`, `pip download` on Linux checks markers against Linux and asks for `SecretStorage`. This is why the build passes `--no-deps`: uv already resolved the full set for Windows. | ✅ | `Build-GuildaRelease.ps1` |
| The lock is reproducible | Running `Update-GuildaWheelhouseLock.ps1` again without `-Upgrade` gives an identical file. | ✅ (uv 0.13.14) | same |
| The release build on Windows with the lock | Not yet run; the first tag after this change runs it. | ⏳ release workflow | — |

## NuGet lock files (2026-12-10)

| Item | Finding | Status | Where |
|---|---|---|---|
| Lock files | `RestorePackagesWithLockFile` writes `packages.lock.json` per project, with `resolved` and `contentHash` for every direct and transitive package. | ✅ (.NET SDK 10.0.115) | six `packages.lock.json` |
| Locked mode and runtimes | With `-r` / `RuntimeIdentifier=win-x64`, restore passes the runtime to referenced projects. A lock without that runtime fails with NU1004 ("The project's runtime identifiers have changed"). Fixed by giving every project in a solution the same `RuntimeIdentifiers`. | ✅ reproduced, then fixed | both `Directory.Build.props` |
| `dotnet restore -r` vs `dotnet publish -r` | `dotnet restore -r X` sets `RuntimeIdentifiers` (plural), replacing the project's list, so it is not a test of the release. The release's `dotnet publish -r win-x64` sets `RuntimeIdentifier`; this was reproduced with `dotnet restore -p:RuntimeIdentifier=win-x64`, which passes in locked mode. | ✅ | — |
| Host runtime in the shell's lock | The self-contained shell, restored on Linux without a runtime, added `linux-x64` to its lock. Defaulting its `RuntimeIdentifier` to `win-x64` (`win-arm64` for ARM64) makes the lock identical for no Platform, x64, ARM64 and an explicit `win-x64`. | ✅ | `Guilda.Ui.Shell.csproj` |
| Reproducible | `--force-evaluate` again gives byte-identical locks. | ✅ | — |
| Tests in locked mode | `CI=true dotnet test`: GuildaPrivSvc 298 passed, UI client 58 passed. | ✅ | — |
| Windows | The Windows CI job (the shell with `Platform=x64`) and the release build. | ⏳ CI on this commit · ⏳ next release | `ci.yml`, `release.yml` |
| Dependabot and NuGet locks | Not confirmed from the docs read whether Dependabot's NuGet updater refreshes `packages.lock.json`. If it does not, its pull request fails CI in locked mode, and the locks are refreshed by hand (`docs/dev/development.md`). | ⏳ the first NuGet pull request | `.github/dependabot.yml` |
