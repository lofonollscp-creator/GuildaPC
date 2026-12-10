# Threat model: GuildaPrivSvc (W5) and the UI boundary (W6)

Scope: the boundary between the unprivileged assistant (`guilda-core`, running as the user) and
`GuildaPrivSvc`, the only GuildaOS component with privileges. Decisions are in
[ADR-0013](../decisions/0013-guilda-privsvc.md). This document grows with each milestone.

## Assets

1. The integrity of Windows' protections: Defender, firewall, updates, SmartScreen, BitLocker, Secure
   Boot, VBS/HVCI, UAC and the event log.
2. The machine-wide configuration the service can change: services, policies and installed software.
3. The journal and audit log (the history of what changed and who asked).
4. The service itself: its binary, its rules and its pipe.

## Actors

| Actor | Trust | Can reach the pipe |
|---|---|---|
| The owner, at the console, in `GuildaUsers` | Trusted for approvals | Yes |
| The model's output (tool calls) | **Untrusted**: it may be steered by prompt injection from files, web pages or mail | Only through `guilda-core` |
| Any other process running as the owner | Untrusted (malware with the user's rights) | Yes, with the user's token |
| Other local users not in `GuildaUsers` | Untrusted | No (DACL, and the token check) |
| Network | Untrusted | No (NETWORK denied) |
| Local administrators | Trusted (they can change everything anyway) | Yes, but refused unless in `GuildaUsers` |

## Threats and mitigations

| # | Threat (STRIDE) | Mitigation | Test / check |
|---|---|---|---|
| 1 | **Spoofing** the caller: a request claims another user or session | Identity comes from the client token and the pipe, never from the request. The request has no identity fields. | Protocol tests: unknown members refused; Python test: no `user`, `sid` or `session` sent |
| 2 | **Pipe squatting**: another process creates `\\.\pipe\GuildaPrivSvc` first and captures clients | `FirstPipeInstance` on the first instance, so the service fails rather than share the name. An instance always exists afterwards, and the DACL grants clients no right to create instances. | ⚠️ VM: start a squatter before the service and confirm the service refuses to start |
| 3 | **Elevation via the model**: injected text makes the model request a harmful change | Typed operations only, with deny lists compiled into the service (Defender, firewall, updates, SmartScreen, AppLocker, Installer elevation, RDP, trusted roots...). T3 is always denied. Every T2 needs the chat approval **and** the service's own dialog, which shows the exact change. | Rules and validation tests; fuzzing; engine tests for every refusal |
| 4 | **Approval bypass by a user-level process**: malware calls the pipe directly, skipping the chat | The service's own dialog runs in the user's session via `WTSSendMessage`, defaults to No and times out. ⚠️ A process running as the user could try to send keystrokes to that dialog. | ⚠️ VM: check UIPI/integrity of the WTS message box (see the verification log) |
| 5 | **TOCTOU between plan and apply** | `apply` carries the plan hash. The hash binds the operation and the state it was computed from, and is compared in fixed time. A changed state gives `conflict`. Undo runs only if the target is still exactly as the change left it. | Engine: stale hash and undo-conflict tests; Python: conflict test |
| 6 | **Registry redirection**: a registry link under `Policies` points elsewhere | Every key on the path is opened with `REG_OPTION_OPEN_LINK` and checked for `SymbolicLinkValue`. Only administrators can create keys there. | Fake-backend test; ⚠️ VM test with a real link |
| 7 | **Path tricks**: `..`, `/`, padded segments, control characters, prefix confusion (`PoliciesX`) | Paths are refused, not normalised. Prefixes are compared by segment, and the deny list also catches prefix extensions (`Windows Defender Security Center`). | Rules tests and 20,000 fuzzed paths |
| 8 | **Argument injection into winget / sc** | Values are validated in the core. Commands run with an argument list, never a shell. The winget helper re-validates with its own patterns. Nothing can start with `-`. | Commands tests; Pester tests of the helper |
| 9 | **Tampering with history** | The journal and audit log live in a SYSTEM-owned folder without inherited access. The audit log is hash-chained, and `--verify-audit` finds edits, deletions and reordering. | Store tests (edit, removal, reorder, garbage) |
| 10 | **Planting files** in the data folder before install (e.g. a junction named `journal`) | The installer refuses a pre-existing folder that is a link or has an untrusted owner, then resets its ACL. | Pester: trusted-owner check |
| 11 | **Replacing the binary** or the winget helper | Installed under `%ProgramFiles%` (admin-only write), checked by the installer. The image path is quoted. | Pester: ACL check, quoted path. ⚠️ Not code-signed yet |
| 12 | **Denial of service**: large or slow messages, many connections | 64 KiB limit checked before reading the body. 60 s read timeout. At most 6 connections. One change at a time (engine lock). | Protocol tests |
| 13 | **Privilege abuse by installers** started by winget | Child processes inherit the reduced privilege list (no SeDebug, SeTcb, SeLoadDriver, SeCreateToken, SeAssignPrimaryToken...). | Pester: privilege list |
| 14 | **Repudiation** | Every apply, undo, refusal and consent answer is audited with the caller's SID, user, session and origin. | Engine tests read the audit |
| 15 | **Information disclosure** through the pipe | The service returns plans and the recent journal (summaries) only to `GuildaUsers`. It never reads files or secrets for the client. | — |

## Accepted risks

- **LocalSystem** (owner's choice) is more powerful than a virtual account. The mitigations are the
  reduced privilege list and the narrow typed API.
- **An administrator can change anything**, including this service. That is expected on Windows.
- **Restore points are best effort.** Windows makes at most one per 24 h by default, and they do not
  cover user data. The exact per-operation undo is the primary mechanism.
- **Not code-signed yet** (W10).

## W6: the daemon, the shell and the terminal

Scope: the per-user pipe between the UI (the WinUI shell, later Tauri) and `guilda-core`, the saved
history, notifications and the PowerShell module. Decisions are in
[ADR-0014](../decisions/0014-ui-shell-and-protocol.md).

New assets: the conversation history (personal data), the approval channel (an approval in the UI
authorises a change), and the user's API keys (still in Credential Manager; the daemon reads them, the
UI never does).

| # | Threat (STRIDE) | Mitigation | Test / check |
|---|---|---|---|
| 16 | **Another user or the network talks to the daemon** | The pipe DACL is `D:P(A;;GA;;;<user SID>)`, with no inherited entries. `PIPE_REJECT_REMOTE_CLIENTS` is set. | Windows CI: the pipe serves the user. ⚠️ VM: a second user is refused |
| 17 | **Squatting `guilda-core-<SID>`**: a process creates the pipe first and plays the daemon to capture prompts and approvals | The daemon uses `FILE_FLAG_FIRST_PIPE_INSTANCE` and refuses to start if the name exists. The shell checks that the server's PID is the process it launched, and that the server's token belongs to the same user. | Windows CI: a second server is refused. ⚠️ VM: the shell refuses a fake server |
| 18 | **Another process running as the user approves a change** through the pipe | Accepted for T1: such a process already has the user's rights over the same files. For T2, GuildaPrivSvc still shows its own dialog (#4). | — (accepted risk) |
| 19 | **Model output that looks like UI** (fake buttons, "already approved") | Approvals are drawn from `approval.requested` fields, never from the chat text. Tool input is shown as plain text. | View-model tests |
| 20 | **A forgotten approval is approved later by accident** | An unanswered approval expires after 300 s. A client that disconnects rejects everything it had pending. A cancelled turn closes its approvals. | Conformance vectors 03–05, server tests |
| 21 | **History read by another user or from a disk copy** | One file per conversation, encrypted with DPAPI (user scope, fixed entropy), mode 0600 on other systems. Ids are validated (`^[0-9a-f]{32}$`), so a request cannot name a path. Private chats are never written. | History tests; Windows CI DPAPI round trip |
| 22 | **Malformed or huge messages** crash the daemon or exhaust memory | NDJSON lines are limited to 1 MiB. Every parameter is type-checked, and errors use JSON-RPC codes without stack traces. | Server tests, conformance vector 01 |
| 23 | **Hijacking the Python the shell starts** (a planted `guilda_core` or `python.exe`) | The shell runs `-P -m guilda_core.server` (no current folder on `sys.path`) from `%LOCALAPPDATA%\GuildaOS`, and only uses absolute PATH entries. ⚠️ With the venv setup (until W10) the code comes from wherever the venv points, which the user can write to. | `CoreProcess` tests. W10 moves the runtime under `%ProgramFiles%` |
| 24 | **Ctrl+G runs something harmful** | `guilda suggest` has no tools. The suggestion replaces the line but is never run: the user must press Enter. An error being explained is wrapped as untrusted input. | CLI tests, Pester tests |
| 25 | **Secrets leak to the provider** from the terminal | Only the typed request, the current folder and the error text are sent. The docs warn not to use it on lines with passwords. | — (documented) |
| 26 | **Notifications leak content** on the lock screen | Toasts say only that an approval is waiting and name the tool, never the arguments. | ⚠️ VM |

### Accepted risks (W6)

- A process running as the user can use the daemon as the user does (#18). The second approval for
  T2 is the boundary that matters.
- Until W10 the daemon's Python code lives in a user-writable venv (#23).

## Open checks (VM)

See [`docs/verification/2026-12-w5.md`](../verification/2026-12-w5.md) and
[`docs/verification/2026-12-w6.md`](../verification/2026-12-w6.md).
