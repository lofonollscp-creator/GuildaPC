# Add a provisioning profile

A profile is a list of settings that `Invoke-GuildaProvision.ps1` applies. A run can be previewed with
`-WhatIf`, journals every change, and can be undone with `-Undo`. Read
[ADR-0009](../decisions/0009-provisioning-engine-and-profile-format.md) and
[ADR-0010](../decisions/0010-software-installation.md) first.

> A personal change does not need a new shipped profile. Use a **local package** instead
> ([guide](../user/en/local-packages.md)): updates never overwrite it, and it can go into your own ISO.

## 1. The file

Create `provisioning/profiles/<name>.psd1`. The name is lower-case letters, digits and `-`.

```powershell
# SPDX-License-Identifier: GPL-3.0-or-later
# GuildaOS profile "audio": a short line on what it is for.
@{
    Description = 'GuildaOS audio: recording and editing tools.'
    Version     = '1.0.0'
    Includes    = @('essentials')          # other profiles first; cycles and duplicate Ids are errors
    Settings    = @(
        @{ Id = 'audio.audacity'; Type = 'WinGetPackage'; PackageId = 'Audacity.Audacity'
            Description = 'Audacity audio editor.'
            Explain = 'Editor de audio Audacity.'                  # the didactic mode, in Spanish
            Linux = 'apt install audacity.' }                     # the equivalent on Linux
    )
}
```

Rules every setting follows (the engine checks them):

- **Id** is lower case (`a-z`, digits, `.` and `-`), by convention `<profile>.<name>`, and unique across everything the profile includes.
- **Type** is one of the following: `Registry`, `AppxPackage`, `OptionalFeature`, `File`, `LanguagePack`,
  `WinGetPackage`, `OfficeC2R`, `WslDistribution` or `PowerShellModule`. Each type has its own keys; see the
  existing profiles.
- **Description** is required, in English. Add **Explain** (Spanish) and **Linux** (the equivalent there)
  to every setting, as the shipped profiles do.
- **Registry paths** are relative and stay under `Hive`. `File` destinations stay under `{GuildaData}`.
- **winget packages** come only from the community source.
  - They install machine-wide unless `Scope` says otherwise.
  - `Optional = $true` makes a package opt-in.
  - Run `tools/software/Test-GuildaWinGetIds.ps1 -ProfileName <name>` on Windows to check that every id
    exists, and log the result in `docs/verification/`.
- **`LegalNotice`**, at the top level, is shown before the profile applies. The `pentest` profile uses it.
- **Never** a setting that touches the protections on the never-list: Defender, the firewall, UAC,
  SmartScreen, BitLocker, Secure Boot, VBS/HVCI, Windows Update and the boot configuration. Never remove
  servicing, Defender or WebView2 either. The tests look for these.

A new kind of setting is a new `Type`. It needs engine code (`Guilda.Provision.psm1`: validation, test,
set and undo), its own tests and an ADR.

## 2. Tests

Profiles are tested in `tests/unit/provisioning/`. Add the new profile to the lists that load every profile
(for example `software profile definitions` in `Guilda.Software.Tests.ps1`), so that it gets these checks:

- it loads and validates;
- every setting has `Explain` and `Linux`;
- nothing touches the never-list;
- only the winget community source is used.

If the profile goes into `full`, update the `full` test. Then run `pwsh ./build.ps1`.

## 3. Try it

In the test VM:

```powershell
.\provisioning\Invoke-GuildaProvision.ps1 -Profile audio -WhatIf
.\provisioning\Invoke-GuildaProvision.ps1 -Profile audio
.\provisioning\Invoke-GuildaProvision.ps1 -Undo
```

The builder can bake a profile into an ISO as the first-logon profile ([builder guide](../user/en/builder.md)).

## 4. Docs

Add the profile to `docs/user/en/software.md` and `docs/user/es/software.md` (or `provisioning.md` for
system settings), with what it installs and why.
