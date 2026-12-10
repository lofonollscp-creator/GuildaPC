# ADR-0013: GuildaPrivSvc, the privileged service (W5)

- **Status:** accepted (owner, 2026-12-10)
- **Date:** 2026-12-10
- **Milestone:** W5

## Context

Spec §3.3 and §8.5: the assistant never runs as administrator. Privileged changes go through a minimal
Windows service with an explicit policy, a typed API, a pipe restricted to `GuildaUsers`, restore
points, an audit trail and rollback. Spec §11 sets the W5 acceptance criteria: approved T2 changes that
`guilda undo` reverts, plus policy tests and argument fuzzing. Spec §12 requires at least 90% coverage
of the policy and the service.

## Decisions taken with the owner (W5 kickoff)

| Topic | Decision | Why |
|---|---|---|
| Operations in W5 | **Services** (start, stop, start type), **machine policies** (values under `HKLM\SOFTWARE\Policies`) and **winget** (install, uninstall). Each operation has an exact undo. | The most common T2 changes, and every one can be put back exactly. |
| Service account | **LocalSystem with a reduced privilege list** (`sc privs`). | Installers started by winget need machine-wide rights. A virtual account would need many ACL grants. |
| Reversibility | **Exact undo per operation**, plus **one System Restore point a day**, made at the day's first change. | A restore point before every change is slow, and Windows skips any made within 24 h of the last one. |
| Approval | **The service asks too**: after the chat approval, it shows its own Windows dialog in the caller's session (`WTSSendMessage`). The dialog lists the exact change, defaults to No and times out after 120 s. | Text produced by the model, or a compromised user process, cannot approve a change alone. |

## Decisions taken while building

- **Two .NET projects.** `Guilda.PrivSvc.Core` (net10.0) holds everything that decides: the protocol, the
  rules, the operations, plans, undo, the journal and the audit log. It is built and tested on any OS.
  `Guilda.PrivSvc` (net10.0-windows) is a thin host: the pipe server and the real backends. The
  coverage gate (90% line and branch, enforced by `dotnet test` with coverlet) applies to the core. At
  the end of W5 it reached 99.6% line and 96% branch coverage.
- **Protocol:**
  - A 4-byte little-endian length, then UTF-8 JSON in snake_case, at most 64 KiB per message.
  - Unknown members and numeric enum values are refused.
  - Actions: `ping`, `plan`, `apply`, `undo`, `journal`.
  - **`apply` must carry the hash of the plan** (SHA-256 of the canonical operation plus the state it
    was computed from, compared in fixed time). What runs is exactly what was approved; if the system
    changed in between, the answer is `conflict`.
- **Fixed rules, compiled into the service:**
  - Protected services (Defender, firewall, Windows Update, BitLocker, licensing, core OS, the service
    itself) may only be started. Drivers are refused.
  - Registry writes only go strictly below `HKLM\SOFTWARE\Policies`. Paths are refused, not
    normalised, if they contain `/`, `.`/`..`, empty or space-padded segments, or control characters.
  - A deny list of policy subtrees covers Defender, firewall, updates, Device Guard, BitLocker,
    `Windows\System`, AppLocker/SRP, Installer, PowerShell, event log, credential delegation,
    SMB/Lanman, RDP, point-and-print, cryptography and trusted roots, WinRM, WER and telemetry.
  - Value names containing SmartScreen, Defender or Firewall are refused.
  - Writes never go through registry links.
  - winget ids and versions must match strict patterns. Packages GuildaOS needs (App Installer,
    WebView2, Edge, PowerShell, Terminal, VC++ runtime, .NET 10) are never uninstalled.
- **Undo** re-validates against today's rules. It only runs when the target is still exactly as the
  change left it (otherwise `conflict`), asks again, and journals the undo. Undo of a registry set
  removes only the keys that set created, and only if they are empty.
- **Journal** stores one JSON file per change (before/after snapshot and status). The file is saved as
  "interrupted" before the change runs, so a crash mid-change leaves a trace.
- **Audit log** is append-only JSONL. Each line holds the SHA-256 of the previous line.
  `GuildaPrivSvc.exe --verify-audit` reports the first edited, removed or reordered line.
- **Pipe security:**
  - DACL: SYSTEM full; Administrators and `GuildaUsers` read/write; NETWORK denied. Clients get no
    right to create pipe instances.
  - The first instance uses `FirstPipeInstance`, so the service fails rather than serve a pipe
    someone else created first.
  - The caller's user, session and `GuildaUsers` membership come from its token (`RunAsClient`) and
    the pipe (`GetNamedPipeClientSessionId`), never from the request.
- **winget as SYSTEM goes through the `Microsoft.WinGet.Client` module**, not the winget CLI. Microsoft
  documents that the CLI is not supported in the system context and that the module is. The service
  runs its own `Invoke-GuildaWinget.ps1` with `pwsh -File` and an argument list. Every value is
  validated in the core and again by the script's own parameter patterns.
- **Restore point detection:** a newer `SequenceNumber` means a point was created. Windows reports
  success even when it skipped the point because one exists within 24 h, so the sequence number is
  the only reliable signal. In that case the service records that the day is covered and does not
  report a failure.
- **Python side (guilda-core 0.6.0):** a pipe client and the tools `system_service`, `system_policy`,
  `system_package` (T2) and `system_changes` (T0). These tools exist only when the service answers.
  A T2 call previews the plan, the user approves that text, and the apply carries that plan's hash.
  **T3 is now always denied.** `guilda undo --system [ID]` lists and reverts system changes.
- **Install** (`provisioning/privsvc/Install-GuildaPrivSvc.ps1`, `-WhatIf` supported):
  - Creates the `GuildaUsers` group.
  - Copies the service to `%ProgramFiles%\GuildaOS\privsvc` and checks that only administrators can
    write there.
  - Creates the data folder `%ProgramData%\GuildaOS\privsvc`, owned by SYSTEM with no inherited
    access (administrators read only). A pre-existing folder that is a link, or has an untrusted
    owner, is refused.
  - Registers the service with a quoted image path, a reduced privilege list, a service SID,
    recovery actions and a service DACL (interactive users may only query it).

## Where this differs from the spec (this ADR overrides it)

| Spec | W5 | Reason / follow-up |
|---|---|---|
| Dedicated or virtual account, restricted service SID (§8.5) | LocalSystem with reduced privileges, unrestricted service SID | Owner's choice. A restricted SID would block the HKLM policy writes. |
| Restore point + VSS + `reg export` + config-repo commit before **every** T2/T3 operation (§3.1, §8.5) | Exact undo per operation (the journal stores the previous value, which is equivalent to a `reg export` of that one value) plus a daily restore point | Owner's choice. VSS and the config repository come with self-modification (W9). |
| Elevation delegated to UAC | The service's own confirmation dialog. The caller is a `GuildaUsers` member, not an elevated administrator. | UAC prompts for credentials of an administrator; the service already has the rights, so what it needs is the user's consent to this exact change. |
| `guilda rollback <id>` | `guilda undo --system <id>` | One verb for both user and system changes. |
| Own Event Log channel (§3.2) | Hash-chained file only | Deferred to W6 with the UI (needs a manifest). |
| Audit includes model and prompt summary (§3.2) | Origin text from the client (`guilda chat`, `guilda undo`) | The prompt summary is client-side data the service cannot verify; it will be added to the client's own log in W6. |
| Code signing of every binary (§8.5) | Not signed; the installer warns | ⚠️ Signing options must be verified and chosen with the owner (W10). |
| WDAC/AppLocker over the install directory (§8.5) | Admin-only ACL, checked by the installer | WDAC policy comes with hardening (W8). |
| "Administrador libre" privileged shell mode (§8.5) | Not implemented | Out of scope for W5; it would need its own ADR. |

## Consequences

- No T3 change can be made from the assistant. T2 changes need two approvals and can be undone.
- winget changes depend on PowerShell 7 and `Microsoft.WinGet.Client` being installed for all users.
- Installers started by winget run with the reduced privilege list. One that needs a dropped privilege
  (for example to load a driver) fails, and the failure is reported. This is intended.
- Undo of an uninstall reinstalls the same version only while that version is still in the winget
  repository.

## Alternatives considered

- **Running PowerShell commands as administrator.** Ruled out by the spec: operations must be typed.
- **Calling the winget CLI from SYSTEM via the App Installer folder.** It works in some setups, but
  Microsoft documents it as unsupported.
- **A gRPC or HTTP API on localhost.** Rejected: a named pipe with a DACL and token-based identity is
  simpler, and it is not reachable from the network.
