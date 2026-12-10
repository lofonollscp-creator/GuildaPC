# ⚠️ Verification log — the final ISO (2026-12-10, ADR-0021)

Status: ✅ verified · 🟡 partially verified · ⏳ to check in a VM or later · ⛔ could not check here.

| Item | Finding | Status | Where |
|---|---|---|---|
| Python full installer in 3.14 | Deprecated since 3.14; "will not be produced for Python 3.16 or later". It is still produced for 3.14. | ✅ (`python/cpython`, branch 3.14, `Doc/using/windows.rst`, "The full installer (deprecated)", cloned 2026-12-10) | ADR-0021 |
| Unattended options | `/quiet`; `InstallAllUsers` (default 0); `PrependPath`; `Include_test`; `Include_launcher`; `InstallLauncherAllUsers`; `/log`. The documented example is `python-3.9.0.exe /quiet InstallAllUsers=1 PrependPath=1 Include_test=0`. | ✅ (same file, "Installing without UI") | `Get-GuildaFirstLogonCommand` |
| All-users install folder | Documented as `%ProgramFiles%\Python X.Y`. `Install-GuildaOS.ps1` also asks the `py` launcher (`py -3.14`), so the exact folder name does not matter. | 🟡 the folder name is checked in the VM | `Install-GuildaOS.ps1` (`Find-GuildaPython`) |
| Python install manager (PEP 773) | It replaces the full installer from 3.14 on (MSIX, Store). Python's docs give the legacy MSI for administrative installs, with "see documentation before use". | 🟡 (search results: peps.python.org/pep-0773, python.org downloads) | ROADMAP |
| Python installer signature | Expected organisation: Python Software Foundation. | ⏳ checked by `Get-AuthenticodeSignature` on Windows at the first build | stage 01 |
| Release zip layout | `Complete-GuildaReleaseBundle` zips the stage folder with its name (`includeBaseDirectory: true`): one top folder `GuildaOS-<version>-win-x64` with `manifest.json`. `SHA256SUMS` has `<sha256>  <name>.zip` lines. | ✅ (code: `tools/release/Guilda.Release.psm1`) | `Expand-GuildaReleaseBundle`, `Get-GuildaSha256SumsEntry` |
| The release's Python | The release workflow uses Python 3.14 (`setup-python`), and the wheelhouse lock targets cpython 3.14 win_amd64. `python-version.txt` records `3.14`. | ✅ (code) | ADR-0020 |
| FirstLogonCommands | They run in order, once, and synchronously; each command line is at most 1024 characters (the builder checks this). They run elevated for an administrator, as the W3 profile step already relies on. | 🟡 the order and the 1024 limit are tested; elevation is checked in the VM | `Guilda.Unattend.psm1` |
| `pwsh -File` with an array parameter | `-File` passes `Runtime,PrivSvc` as one string, which `ValidateSet` refuses. `-Command "& '...' -Component Runtime,PrivSvc"` binds an array. | ✅ (PowerShell behaviour, known) · ⏳ in the VM | `Get-GuildaFirstLogonCommand` |
| Nested virtualization | `Set-VMProcessor -ExposeVirtualizationExtensions $true` with static memory; the VM must be off. | 🟡 (Hyper-V documentation, from memory; it is applied before the first start) · ⏳ on the host | `New-GuildaTestVM -NestedVirtualization` |
| The whole pipeline | Pester runs stages 01–10 with a fake release zip (SHA256SUMS, manifest, version, components, Python name and signature, the re-check at stage 06). | ✅ (84 builder tests) | `tests/unit/builder` |
| A real final ISO | Built from an official 26H2 ISO, the v1.0.0-rc.1 release zip, PowerShell 7 and Python 3.14, and installed in a VM. | ⏳ the owner, on Windows | [guide](../user/en/final-iso.md) |
| One-command defaults | PowerShell `v7.6.11` is the newest 7.6 (LTS) tag and Python `v3.14.11` the newest 3.14 tag (`git ls-remote --tags` on PowerShell/PowerShell and python/cpython, 2026-12-10). python.org is not reachable from this session, so the installer file is not checked here. | 🟡 tags ✅ · ⏳ the files download on Windows | `New-GuildaFinalIso.ps1` |
| Artifact of a hand-started run | `release.yml` has `workflow_dispatch`. On a branch it builds, attests and uploads the `GuildaOS-<version>` artifact (zip, SHA256SUMS, SBOM, notes), and skips the draft release (`github.ref_type == 'tag'`). | ✅ (code) · ⏳ first run | `-RunId` |
