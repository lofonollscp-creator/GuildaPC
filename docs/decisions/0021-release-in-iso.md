# ADR-0021: The GuildaOS release inside the ISO, installed at the first sign-in

- **Status:** proposed (owner's choices of 2026-12-10, pending acceptance after the first VM build)
- **Date:** 2026-12-10
- **Milestone:** after W10 ("leave everything ready for the final ISO")

## Context

The W3 builder (ADR-0011) makes an ISO with your official Windows 11, the month's updates, a
conservative debloat and the GuildaOS *layer*: the provisioning engine and profiles. GuildaOS itself is
not in it. The assistant, GuildaPrivSvc, the shell, the terminal module, the chat window and the Claude
Code integration come in the W10 release bundle (ADR-0019), which you install by hand with
`Install-GuildaOS.ps1` once Windows is running.

The owner asked for a final ISO that installs everything. Their choices (2026-12-10):

| Question | Choice |
|---|---|
| GuildaOS in the ISO | **The release bundle inside**, checked by the builder and installed at the first sign-in |
| Components | **All of them**: Runtime, PrivSvc, Shell, Terminal, Chat, ClaudeCode (plus Layer, which they need) |
| Python for the runtime | **The python.org installer inside the ISO**, signature checked, installed offline |
| First-logon profile | **full** (base + web + office + dev) |

## Decisions

### The builder takes a release zip, not the source

- `New-GuildaIso.ps1 -ReleaseBundlePath <GuildaOS-X-win-x64.zip>` takes the zip that the release
  workflow published. The builder never builds GuildaOS itself: the ISO carries the same bytes as the
  release, with its SBOM and provenance attestation.
- **Stage 01** checks it before anything else is done:
  - the zip's SHA-256 against `SHA256SUMS` next to it, or against `-ReleaseBundleSha256`. One of them
    is required;
  - it unpacks the zip into `work\<id>\bundle` and refuses any entry outside that folder (zip slip);
  - every file against `manifest.json` with the repository's `Test-GuildaBundle`, not the bundle's own
    copy. A changed, missing or extra file stops the build;
  - for a signed release, every GuildaOS binary and script must carry a valid signature from one
    publisher (`Test-GuildaBundleSignature`). An unsigned release (rc.1) gives a warning, as the
    installer does, and the guide asks for `gh attestation verify`;
  - the bundle's version must equal this checkout's `VERSION`. The ISO's layer and the bundle are then
    the same release, and the build tells you which tag to check out if they differ;
  - every requested component must be in the bundle.
- **Stage 06** checks the bundle again, in case the work folder changed since stage 01 (a `-Resume`,
  another process). It then copies the bundle to `%ProgramData%\GuildaOS\setup\bundle`, and records the
  version, zip SHA-256, signature state and components in `layer\build.json`.

### Python from the official installer, checked and offline

- `-PythonInstallerPath python-X.Y.Z-amd64.exe`, the python.org *full installer* for Windows x64. It is
  needed only when Runtime is among the components.
- Stage 01 refuses it unless:
  - its name is a final x64 release (`python-3.14.2-amd64.exe`, no pre-release);
  - its MAJOR.MINOR equals the wheelhouse's `python-version.txt` (the wheels are built for one Python);
  - it has a valid Authenticode signature whose organisation is exactly *Python Software Foundation*
    (`Test-GuildaPublisherSignature`).
- At the first sign-in it runs with the documented unattended options: `/quiet InstallAllUsers=1
  PrependPath=1 Include_test=0 Include_launcher=1 InstallLauncherAllUsers=1`, with a log. An all-users
  install is required: `Install-GuildaOS.ps1` refuses a per-user Python for a machine-wide runtime.
- The full installer is deprecated since Python 3.14 and will not be produced for 3.16 or later
  (Python's Windows documentation). It is the documented way to make a silent, all-users install today.
  The move to the Python install manager is on the ROADMAP.

### First sign-in order

The FirstLogonCommands run once, in order, elevated, as the account the ISO creates:

1. PowerShell 7 (MSI, as before);
2. Python for all users (offline);
3. GuildaOS: `Install-GuildaOS.ps1 -Component <all> -Member <account>`, offline, from the copied
   bundle, logged to `%ProgramData%\GuildaOS\logs\guildaos-install.log`;
4. the profile (`full` for the final ISO), which needs the network for winget.

GuildaOS goes before the profile, so a profile that fails without network does not leave the PC without
GuildaOS. `-Command` is used instead of `-File` for the installer, because `-File` would pass the
comma-separated component list as a single string. Each command is checked to fit Windows' 1024
characters.

### Test VM for the full profile

`New-GuildaTestVM -NestedVirtualization` exposes the host's virtualization extensions to the guest, so
the full profile's Hyper-V and WSL2 work inside the VM. The guide suggests 160 GB of disk and 16 GB of
memory for it.

### Defaults

- `-BundleComponent` defaults to every component (the owner's choice). `Install-GuildaOS.ps1`'s own
  defaults do not change.
- `-FirstLogonProfile` still defaults to `base`, which is quicker for VM iterations. The final ISO's
  command in the guide passes `full`.

## Consequences

- One ISO installs Windows, the updates, GuildaOS and the full profile, without anything typed after the
  password. Everything except the profile is installed without network.
- The ISO holds the bundle (hundreds of MB) and the Python installer. They stay in
  `%ProgramData%\GuildaOS\setup`, so `Install-GuildaOS.ps1` can be run again if the first sign-in fails.
- A new GuildaOS release means a new ISO only for new installations. Installed PCs update with
  `guilda update` (ADR-0019).
- Same as before: the ISO is for this machine only (ADR-0002), the account password is Base64 in
  `autounattend.xml`, and the ISO is tested in a VM before any physical PC (spec §16.7).

## Alternatives considered

- **Building GuildaOS from source inside the builder:** this would need the .NET SDK, Rust, Node and
  Python on the build machine, and the ISO would contain unattested binaries. Rejected.
- **Python with winget at the first sign-in:** this needs the network and depends on the winget source
  being available. The owner preferred offline.
- **The Python install manager (MSIX):** it is the future, but a silent, all-users, offline install of
  a pinned version from it is not documented as simply yet. Revisit before Python 3.16.
- **Install GuildaOS at the end, after the profile:** a long profile without network would delay or
  block GuildaOS. Rejected.

## Verification

See [`docs/verification/2026-12-final-iso.md`](../verification/2026-12-final-iso.md).

## Amendment (2026-12-11): the profile is chosen at the first sign-in; the steps run from one script

The owner checked the project against their own laptop (Intel Core Ultra 5 125U, 16 GB) and asked that
GuildaOS also suit simpler PCs. Their answers (2026-12-11):

| Question | Choice |
|---|---|
| Fixed `full`, or a choice | **The installer asks and offers several options** |
| A hardware check | **Yes**: a read-only `Test-GuildaHardware.ps1` |
| The simplest PC GuildaOS accepts | **8 GB, 4 cores, 128 GB** |

Decisions:

- **Profile menu.** `New-GuildaFinalIso.ps1 -Profile` defaults to `ask` (`New-GuildaIso.ps1
  -FirstLogonProfile ask`). At the first sign-in, `Select-GuildaProfile.ps1 -Register` checks the hardware
  elevated and saves `logs\hardware.json`, then opens a menu at the desktop. It opens at once if the desktop
  is already up, and through the user's `RunOnce` key otherwise. The menu lists `base`, `lite`, `standard`
  and `full`, marks the suggested one and applies the choice through UAC. `0` applies nothing. A fixed
  `-Profile` keeps the old, menu-less behaviour. `pentest` is not offered there, because it has its own
  legal notice.
- **New profiles.** `lite` is `base` + `essentials`. `standard` is `lite` + `web` + `office`. Both are for
  8 GB PCs.
- **Suggestion.** Below 8 GB, `base`. With few cores or a small disk, `lite`. From 8 GB, `standard`. From
  16 GB, with 4 cores, 128 GB and virtualization, `full`. A test VM gets half the host's memory, between 4
  and 16 GB. The guides gave it 16 GB, which a 16 GB PC cannot host; they now say 8 GB.
- **Hardware check** (`provisioning/hardware/`). It is read-only: CIM, `Get-SecureBootUEFI`, `Win32_Tpm`
  and `Get-BitLockerVolume`. It reports what stops or slows an install:
  - legacy BIOS, Secure Boot, the 2023 CA in the db, the TPM version and virtualization;
  - an Intel VMD/RST controller, which needs the maker's driver in `-DriverPath`;
  - a Wi-Fi-only PC;
  - a Home firmware licence, which needs `-ImageName 'Windows 11 Home'` and never an activation bypass;
  - BitLocker on, so the user saves the recovery key first.

  It reads only the firmware key's edition description, never the key.
- **One first-logon script.** Microsoft documents that FirstLogonCommands "now work like
  AsynchronousCommand": they start together and do not wait for each other. The steps depend on each
  other (PowerShell 7 → Python → GuildaOS → profile). Stage 06 therefore writes
  `setup\firstlogon.cmd`, which uses `start /wait` for the installers, and stage 07 adds a single
  FirstLogonCommand that runs it, logged to `logs\firstlogon-steps.log`.
