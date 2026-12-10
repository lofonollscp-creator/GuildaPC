# ADR-0009: Provisioning engine with its own journal; profiles as PowerShell data files

- **Status:** accepted. **Partially supersedes ADR-0007** for system settings. Its plan to install software with WinGet Configuration / DSC v3 is superseded by [ADR-0010](0010-software-installation.md).
- **Date:** 2026-12-10
- **Milestone:** W1

## Context

ADR-0007 proposed expressing every profile as a DSC v3 document. Building W1 showed three gaps:

1. **Undo.** Spec principle 1 requires that every change can be reverted. DSC v3 converges to a
   desired state but does not record the previous one, so it has no per-run undo journal.
2. **Default user profile.** User settings must reach the current user *and* new accounts
   (`C:\Users\Default\NTUSER.DAT`, loaded with `reg load`). No DSC resource does this.
3. **Edition-awareness and didactic mode.** Some policies are honoured only on Enterprise/Education
   (`DisableWindowsConsumerFeatures`, `LockScreenImage`), others need a different value per edition
   (`AllowTelemetry`). Each setting should also carry an explanation and its Linux equivalent (spec section 16.3).

## Decision

- **`provisioning/modules/Guilda.Provision`** is a small engine with typed settings: `Registry`
  (Machine/User hive, verified after the write), `AppxPackage`, `OptionalFeature`, `LanguagePack`
  and `File` (only under `%ProgramData%\GuildaOS`).
- **Profiles are `.psd1` data files** (`provisioning/profiles/<name>.psd1`), loaded with
  `Import-PowerShellDataFile`, which **cannot execute code**. Includes are resolved with cycle and
  duplicate checks, and every setting is validated (relative registry paths, no `..`, known kinds and editions).
- **Apply** = preview → restore point (best effort) → per-target journal entry with the previous
  state → `reg export` of touched keys → change → verify. **Undo** replays the journal in reverse.
  Appx removals are reported as *Irreversible* (reinstall from the Store).
- **Idempotency**: when the preview finds nothing to change, no restore point and no journal are
  created. The second run reports `NoChange` for everything (W1 acceptance).
- Software installation (W2) keeps **WinGet Configuration on DSC v3** (`*.dsc.yaml`), invoked from
  the same orchestrator. Undo there means uninstall, and that is recorded in the journal too.

## Consequences

- The engine runs and is tested on any OS through mocked backends. Only the thin backend functions
  touch Windows APIs, and those are covered by the VM tests.
- Profiles are not portable to other DSC tooling. An exporter to DSC v3 is possible later if needed.
- The spec's `profiles/*.dsc.yaml` naming now applies to software profiles only.

## Alternatives considered

- **DSC v3 only**, with a separate snapshot step before each run: it captures far more than needed
  and cannot target the Default user hive.
- **JSON/YAML profiles**: JSON has no comments, and YAML needs an extra module on fresh machines.
  PowerShell data files are native and safe.
