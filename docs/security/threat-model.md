# Threat model: GuildaPrivSvc (W5), the UI boundary (W6), attachments, Tauri and Explorer (W6b), MCP (W7), pentest (W8)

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

## W6b: attachments, the Tauri window and the Explorer menu

Scope: files sent with a message (protocol 1.1), the Tauri chat window and its webview, the "Ask Guilda"
COM DLL, `WM_COPYDATA` between shell instances, and the VM-only test certificate. Decisions are in
[ADR-0015](../decisions/0015-tauri-explorer-attachments.md).

New assets: the user's files (the daemon now reads them on request), and on the test VM, the private key
of the test signing certificate.

| # | Threat (STRIDE) | Mitigation | Test / check |
|---|---|---|---|
| 27 | **A client makes the daemon read a file the user did not choose** (`C:\Users\me\.ssh\id_ed25519`) and send it to the provider | The daemon reads only what `session.send` names, as the user, with no more rights than the client. The Tauri window accepts only paths it produced itself from a user action (picker, drop, `--ask`), so script in the webview cannot name others. The WinUI window only sends what the user attached. | Rust `grants` tests; `session_send` refuses with `not_chosen` |
| 28 | **Resource exhaustion or hangs through attachments** (a huge file, a FIFO, `\\.\` devices) | At most 10 files, 512 KiB of text, 5 MiB per image, 20 MiB in all. Device paths are refused, files are opened non-blocking and checked with `fstat` on the open handle. Type from content, never from the extension. | Core attachment tests; conformance vector 07 |
| 29 | **Prompt injection from an attached file** | File text is wrapped in `<untrusted source="file">`, like tool output. Any action the model then proposes still needs the user's approval (and GuildaPrivSvc's dialog for T2). | Core tests of the wrapper |
| 30 | **A compromised webview** (rendered model output, a malicious dependency) | Capabilities `core:default` only: no `fs`, `shell`, `opener` or `dialog` permissions. Strict CSP, `freezePrototype`, no `{@html}`. Only ten commands, each type-checked on the Rust side; notifications forwarded from a whitelist. The webview never sees the pipe. | Capability file review; notification whitelist test; Vitest view-model tests |
| 31 | **The Tauri window talks to a fake daemon** | Same check as the shell (#17): the pipe server's process must run as the same user (`GetNamedPipeServerProcessId`, token SID). | ⚠️ VM |
| 32 | **A same-user process sends `WM_COPYDATA`** to the shell to queue files | The message needs a fixed tag, is bounded (64 paths, fixed byte limit), malformed data is dropped, and only absolute paths are kept. Files are only queued: nothing is sent until the user presses Send, and the user sees the list. A same-user process could read those files itself anyway. | `AskMessage` tests. Accepted risk |
| 33 | **The Explorer DLL crashes or hangs Explorer** | It runs in `dllhost.exe` (`com:SurrogateServer`), holds no state, parses no file content, and only starts `GuildaShell.exe` from its own folder with an argument list (no shell). | ⚠️ VM |
| 34 | **Planting `GuildaShell.exe` next to the DLL** | The external location is the program folder chosen at install. In the test VM it may be user-writable; from W10 it is under `%ProgramFiles%`. | ⚠️ W10 |
| 35 | **The test certificate is abused** to sign other code that the machine then trusts | VM only (the script refuses physical PCs). Non-exportable key, created on the VM, never committed. Trusted only in `TrustedPeople` (package signing), not as a root. Six-month lifetime. `-Uninstall` removes it. | Pester: VM guard, subject and marker. ⚠️ VM: `-Uninstall` leaves no certificate |

### Accepted risks (W6b)

- A same-user process can queue files in the chat (#32); it gains no access it did not have.
- Until W10 the Explorer menu is unsigned for real use, so it exists only in the test VM.



## W7: guilda-mcp and Claude Code

Scope: the `guilda-mcp` stdio server, the system `CLAUDE.md` and skills in Claude Code's managed folder,
and the per-user registration script. Decisions are in [ADR-0016](../decisions/0016-mcp-and-claude-code.md).

| # | Threat (STRIDE) | Mitigation | Test / check |
|---|---|---|---|
| 36 | **An MCP client bypasses the policy** that the chat enforces | Both front ends call the same `run_tool` step (validation, policy, preview, approval, untrusted wrapping). Tools the policy denies are neither listed nor callable; T3 is refused. | `guilda-mcp` tests: T3 hidden and refused, bad calls |
| 37 | **Claude Code (or a prompt injection in it) makes system changes without the user** | The delegated approver only covers T1 and T2. T2 still needs GuildaPrivSvc's own Windows dialog, which the MCP server cannot answer. A declined dialog is returned as an error, and the instructions say it is final. | T2 sequence test with a fake service; ⚠️ VM |
| 38 | **Prompt injection through tool output** (a file read by `fs_read`) | Output is wrapped in `<untrusted>` exactly as in the chat; `CLAUDE.md` repeats that such text is data. | `guilda-mcp` untrusted-marking test |
| 39 | **Another process talks to the server** | stdio only: the client starts the server as the calling user. Nothing listens. | Design |
| 40 | **Tampering with the system `CLAUDE.md` or skills** to steer Claude Code | They live in `C:\Program Files\ClaudeCode`, writable by administrators only. The script never overwrites a `CLAUDE.md` without the GuildaOS marker. The rules guide Claude Code but are not a boundary (#37 is). | Pester: marker and refusal tests |
| 41 | **Repudiation of changes made through Claude Code** | GuildaPrivSvc audits them with origin `guilda-mcp`; T1 writes go to the undo journal. | Test (origin); ⚠️ VM: audit log |
| 42 | **A user allows `mcp__guilda__*` for good** in Claude Code | Accepted: T1 writes stay in the journal and undoable; T2 still raises GuildaPrivSvc's dialog. | Accepted risk |

### Accepted risks (W7)

- Claude Code can run shell commands as the user under its own prompts; `CLAUDE.md` cannot prevent that.
- Permanently allowed T1 tools write without asking (#42).

## W8: pentest profile, tools, lab and scope

Scope: the `pentest` provisioning profile and its legal notice, `Install-GuildaPentestTools.ps1` and
`tools.toml`, the Hyper-V lab (`tools/lab/`) and `guilda scope`. Decisions are in
[ADR-0017](../decisions/0017-pentest.md).

New assets: the host itself (offensive tools now sit on it), the lab network, and the scope log.

| # | Threat (STRIDE) | Mitigation | Test / check |
|---|---|---|---|
| 43 | **Weakening the host's protection** so that flagged tools run | No Defender exclusion, at all (owner's choice, stricter than spec §7.6). No script touches Defender, the firewall or other protections. Tools Defender flags go in WSL Kali or the lab VM. | Pester: profile only has WSL and winget items; installer contains no `MpPreference`/firewall calls |
| 44 | **A tampered tool download** | Windows GUI tools come from winget (manifest hashes). Kali packages come from Kali's signed apt repository. A `[[download]]` entry needs an https URL and a SHA-256 pin; the file is checked before unpacking, and nothing ships with one today. | Pester: manifest validation, hash check order |
| 45 | **Command injection through `tools.toml`** (a package name such as `nmap;reboot` or `--allow-unauthenticated`) | Strict parser; package names must match Debian's grammar; the script is fed to `sh` on stdin, not a command line; download names and versions are checked so they cannot leave `C:\GuildaLab\tools`. | Pester: parser and validation refusals |
| 46 | **The vulnerable target is reachable from a real network** | It runs on a Private switch with no host or internet access. During its one-time setup on the Default Switch the apps do not run: a boot-time gate starts them only when the VM has no default route, and ports are published on the lab address only. | Pester: gate and compose tests; ⚠️ VM: no port answers while on the Default Switch |
| 47 | **Lab VMs are confused with others** (the tooling deletes or reverts the wrong VM) | Only VMs and switches carrying the GuildaOS lab marker are touched; an existing non-Private `GuildaLab` switch is refused. | Pester |
| 48 | **A tampered Ubuntu image or Kali disk** | The Ubuntu image must match `SHA256SUMS` (or a given hash) before conversion. The Kali disk is the user's download from kali.org; GuildaOS copies it and does not check it. | Pester: mismatch refused. Accepted risk for Kali; the docs tell the user to check Kali's published hash |
| 49 | **Secrets in the lab** (the target's login and DVWA's database password) | Random per lab, shown once, never stored by GuildaOS; the setup seed ISO is deleted when the lab is isolated. Inside the target they stay in cloud-init's files, which is acceptable for a disposable lab VM. | Pester: no fixed password in the compose file |
| 50 | **Testing targets without authorisation** | Legal notice that must be accepted (`-AcceptLegalNotice`, logged). `guilda scope` records targets with a written authorisation and an expiry; wide networks, wildcards and short notes are refused. No AI tool touches the network in W8. | Pester and pytest |
| 51 | **Repudiation or quiet editing of the scope** | Append-only log with user, host and time, each line hashed into the next; `guilda scope log` reports a broken chain. A user can still delete the whole file: the chain detects edits, not destruction. | pytest: edit and deletion detected |

### Accepted risks (W8)

- The Kali disk is not hash-checked by GuildaOS (#48).
- The scope log protects against editing, not against deleting it altogether (#51); it lives in the user's
  profile and the user owns it.
- Npcap, which Wireshark needs, is installed by hand: its free licence does not allow redistribution in
  images or silent installs.

## W9: self-modification (local packages, overlay, local ISO builds)

Scope: the local package format and its checker, the user's package repository and the `local_*` tools,
GuildaPrivSvc's `overlay.apply`, `overlay.remove` and `iso.rebuild`, and the builder's local packages.
Decisions are in [ADR-0018](../decisions/0018-self-modification.md).

New assets: the package repository (`%USERPROFILE%\guildaos-local`), the machine overlay
(`%ProgramData%\GuildaOS\overlay`), the service's own copy of the builder and checker
(`%ProgramFiles%\GuildaOS`), and the ISOs it builds.

| # | Threat (STRIDE) | Mitigation | Test / check |
|---|---|---|---|
| 52 | **The AI changes its own rules** (policy, service, never-list) through self-modification | The repository holds only `packages/`; paths cannot leave `packages/<Name>/` or cross a link. The service runs only its admin-only copy of the checker and builder. Package settings may not name the never-list areas or `Policies\GuildaOS`. | pytest: path refusals; Pester: never-list settings refused; xUnit: layout |
| 53 | **A module that disables protections, elevates or runs generated code** | Every module edit asks, in every autonomy profile. The AST scan refuses forbidden commands, types, text, `-EncodedCommand` and `Start-Process -Verb RunAs`. PSScriptAnalyzer runs when available. Denied manifest keys stop code loading as a side effect. | Pester (scan and manifests), pytest (always ask) |
| 54 | **Getting around a static scan** (string tricks, aliases defined at run time) | Accepted risk: the scan is a guard rail. The module runs with the user's own rights, every edit is asked, shown and kept in git history, and undo is one asked `git revert`. | ADR-0018, accepted risk 1 |
| 55 | **Code run through git** (hooks, fsmonitor, filters in a repository someone else prepared) | Every git command runs with an empty `core.hooksPath`, `core.fsmonitor=false`, no signing and `--no-verify`. `.gitattributes` `* -text` means no line-ending conversion. | ✅ local test that no hook fires, including on revert |
| 56 | **Tampering with a package between consent and use** | `overlay.apply` carries the committed files inline with SHA-256 hashes; the service checks them, checks the package again in staging and swaps it in only when clean. `iso.rebuild` binds its plan to the overlay file hashes, and stage 06 checks every package again. | xUnit, Pester |
| 57 | **A user writes the overlay or the build output directly** | Overlay: SYSTEM and Administrators only, protected ACL. Build output: users read only. Reparse points on service paths are refused. | Pester (SDDL), xUnit; ⏳ VM: `icacls` |
| 58 | **An AI-built ISO that wipes a disk, or that is built from a modified ISO** | No `autounattend.xml` and no first-logon profile in service builds. The ISO must match the official hash manifest and is copied into the service's work folder before it is checked. The dialog shows the ISO, the edition and the packages. | xUnit (command line), builder Pester |
| 59 | **Resource exhaustion** (repeated builds, huge packages) | One build at a time (`Conflict` otherwise); every build asks. Packages are capped at 64 files and 512 KiB; frames at 1 MiB. Cancel kills the builder and discards the image. | xUnit, pytest |
| 60 | **An update silently undoes the user's choice, or the user's override silently hides a security fix** | Overrides are by `Id`, never merged; each apply prints the shipped and the local setting side by side. | Pester (OverrideDiff) |
| 61 | **MCP clients approving module edits without GuildaOS's dialog** | guilda-mcp does not offer always-ask tools; the delegated approver refuses them. | pytest |

### Accepted risks (W9)

- Modules load from the user's repository before anything is applied system-wide (#54, owner's choice).
- Override conflicts are shown, not resolved (#60).

## W10: release, installer and updates

Decisions are in [ADR-0019](../decisions/0019-release.md).

New assets: the release bundle and its `SHA256SUMS`, the release workflow (it holds `contents: write`, an
OIDC token and, once configured, access to the signing account), `%ProgramFiles%\GuildaOS` with its
runtime and `install.json`, and `%ProgramData%\GuildaOS\updates`.

| # | Threat (STRIDE) | Mitigation | Test / check |
|---|---|---|---|
| 62 | **A tampered bundle** (download, mirror, disk) | `manifest.json` lists the SHA-256 of every file; the installer refuses missing, changed or extra files, links and paths that leave the bundle. The zip is in `SHA256SUMS` and has a build provenance attestation. | Pester (tampering, extra file, bad path) |
| 63 | **Swapping the zip between `guilda update`'s check and the elevated install** (TOCTOU in the user's folder) | The elevated `Update-GuildaOS.ps1` copies the zip into an admin-only folder, hashes the copy against the SHA-256 it was given, and installs only from there. | Pester (parse, SDDL), ⏳ VM |
| 64 | **A malicious release server or redirect** | `guilda update` talks only `https` to the GitHub hosts on an allow-list, checked on every redirect, with a 1 GiB cap. `SHA256SUMS` and (with `gh`) the attestation are checked; `update.require_attestation` makes the attestation mandatory. | pytest |
| 65 | **Downgrade to an older release with a known flaw**, or **a release from another publisher** | `Test-GuildaUpgradePath`: no downgrade without `-AllowDowngrade`; once a signed release is installed, unsigned releases and other publishers are refused. | Pester |
| 66 | **A compromised build** (dependency, action, runner) | Tests run before the build; the tag must match `VERSION`; the job runs in the `release` environment (required reviewers possible); output is a **draft** the owner publishes; SBOM and provenance record what went in. | ✅ workflow review · accepted risks 2–3 below |
| 67 | **Stolen signing credentials** | No secret is stored: Azure is reached with OIDC from this repository's `release` environment only; Artifact Signing certificates live 3 days and every signature is timestamped. | ⏳ once the account exists |
| 68 | **A per-user Python hijacked by the user's session runs as the service or for other users** | The runtime is a venv in `%ProgramFiles%` built from a machine-wide Python; a Python under `%LOCALAPPDATA%` is refused. pip installs only from the bundle's wheelhouse (`--no-index`). | Pester (installer decisions) |
| 69 | **The updater updates a developer checkout or something it did not install** | Without `install.json` from the installer, `guilda update` only reports the new version. | pytest |
| 70 | **Uninstall or update loses user data** | The installer never touches settings, history, the journal and audit log, the overlay or the local package repository. | ⏳ VM |

### Accepted risks (W10)

- The release candidate is not code-signed (owner's account pending). SmartScreen warns; checksums and
  attestations are the integrity check.
- ~~The wheelhouse is built from PyPI without a hash lock (#66).~~ Mitigated: see below.
- ~~Actions are pinned by major tag, not commit SHA (#66).~~ Mitigated: see below.

## After W10: supply chain

Decisions are in [ADR-0020](../decisions/0020-supply-chain.md).

| # | Threat (STRIDE) | Mitigation | Test / check |
|---|---|---|---|
| 71 | **A moved or hijacked action tag** runs in the release job (tampering, elevation: write token, OIDC) | Every `uses:` is a full commit SHA. Dependabot proposes updates grouped weekly, after a 7-day cooldown, and a person merges them. | Pester (every `uses:` is pinned) |
| 72 | **A malicious or replaced file on PyPI** goes into the bundle | The wheelhouse comes from a lock with the SHA-256 of every file (`--require-hashes`), binary wheels only (no third-party build code runs), resolved for the Windows target. CI fails when the lock and the pyprojects disagree. | Pester (lock checker, build command) |
| 73 | **A fresh malicious release** is pulled in by an automatic update | The cooldown is 7 days, 14 for a major. Security updates are not delayed. | GitHub's options reference |
| 74 | **A vulnerable locked dependency** stays in the bundle | The dependency graph reads the lock (`requirements.txt`), and Dependabot alerts cover it once they are turned on for the repository (Settings → Code security). The lock is refreshed with `Update-GuildaWheelhouseLock.ps1`. | ⏳ the alerts appear for the repository |
| 75 | **A new or replaced NuGet package**, direct or transitive, goes into GuildaPrivSvc or the shell | Every project commits `packages.lock.json` with content hashes. CI and the release restore in locked mode, which covers `win-x64` too. | Pester (props, a lock with `win-x64` per project) |

## After W10: the final ISO

Decisions are in [ADR-0021](../decisions/0021-release-in-iso.md).

| # | Threat (STRIDE) | Mitigation | Test / check |
|---|---|---|---|
| 76 | **A tampered or corrupted release zip** goes into the ISO and is installed elevated at the first sign-in (tampering, elevation) | Stage 01 checks the zip against `SHA256SUMS` or `-ReleaseBundleSha256`, and every file against `manifest.json` with the repository's checker (not the bundle's). A signed release must have one valid publisher. The guide asks for `gh attestation verify`. Stage 06 checks again before copying. | Pester (hash, changed file, re-check at stage 06) |
| 77 | **A zip entry with `..`** writes outside the work folder (zip slip) | `Expand-GuildaReleaseBundle` resolves each entry and refuses any outside the destination. | Pester |
| 78 | **A fake Python installer** runs elevated at the first sign-in | It must be named like a final python.org x64 installer, match the wheelhouse's Python, and carry a valid Authenticode signature with O=Python Software Foundation. | Pester (name, version, signature refusal) · ⏳ real signature on Windows |
| 79 | **A mismatched layer and bundle** (the ISO built from one commit, the bundle from another) | The bundle's version must equal the checkout's `VERSION`; the message names the tag to check out. | Pester |
| 80 | **Injected first-logon commands** through the account name, component list or installer name | Each is validated against a strict pattern or set before it goes into `autounattend.xml`; each line is checked against the 1024-character limit. | Pester |
| 81 | **Steps out of order** at the first sign-in (FirstLogonCommands start together): `pwsh` runs before PowerShell 7 is installed, and GuildaOS or the profile half-installs | One FirstLogonCommand runs `setup\firstlogon.cmd`, where each step waits for the previous one (`start /wait` for the installers). | Pester |
| 82 | **The hardware check leaks the product key**, or changes the PC | It requests only the key's edition description (`-Property OA3xOriginalProductKeyDescription`); a test refuses any other OA3x property in the module. Every probe is a read (CIM, `Get-SecureBootUEFI`, `Win32_Tpm`, `Get-BitLockerVolume`). | Pester, review |
| 83 | **The profile menu is used to elevate** a script a standard user changed | The menu runs from `%ProgramData%\GuildaOS\layer`, written by the builder, and applies only `base`, `lite`, `standard` or `full` (ValidateSet) through UAC, which the administrator sees. Whether a standard user can write into `layer` is checked in the VM. | Pester · ⏳ ACL in the VM |

### W11: performance tools and profiles

Decisions are in [ADR-0022](../decisions/0022-performance-and-roles.md).

| # | Threat (STRIDE) | Mitigation | Test / check |
|---|---|---|---|
| 84 | **"Optimizing" weakens the PC** (services, Defender, VBS, mitigations turned off) | The performance module has no code that stops services, kills processes or touches security, boot or update settings; the never-list tests scan it and the new profiles. VBS is only explained. | Pester, review |
| 85 | **The startup journal is edited** in `%LOCALAPPDATA%` so that `undo` writes something else | Undo only writes a `StartupApproved` value: same key set, a name that must match a current entry, 12 bytes or removal. It cannot add a Run entry or a command. The journal is the user's own, like the values it restores. | Pester |
| 86 | **A tampered PresentMon download** runs (possibly elevated) | Pinned version, SHA-256 and Authenticode signer (Intel Corporation); a mismatch deletes the file and stops. Downloaded per user, never bundled. | Pester · ⏳ signer in the VM |
| 87 | **The assistant changes startup apps or the power plan** on prompt injection (app names come from the PC) | `startup_app_set` and `game_session` are T1: preview and the user's confirmation. Output of the read tools is marked untrusted. Arguments are checked (`check_value`: no leading `-`, no control characters, length). Windows Security entries are refused. | pytest, Pester |
| 88 | **The game session closes an important process** | It only asks windows to close (`CloseMainWindow`), never kills, and a never-close list protects the shell, security and GuildaOS. | Pester |
| 89 | **An exported package carries something unexpected** to other PCs | It lists winget ids only (pattern-checked), runs the local package checker, and the README asks the owner to review it before use. | Pester |

### W12: security audit, backups, app updates, several PCs, network and local AI

Decisions are in [ADR-0023](../decisions/0023-pc-tools.md). New assets: the backup copies, the shared
report folder, and the DNS settings of the PC.

| # | Threat (STRIDE) | Mitigation | Test / check |
|---|---|---|---|
| 90 | **The audit becomes a way to switch protections off** | `Guilda.Security` only reads: a test rejects any state-changing command in it. Advice only says how to turn a protection *on*; VBS is explained, never changed. | Pester |
| 91 | **A backup destroys data** (mirror deletes, restore overwrites, destination inside a source) | No `/MIR` or `/PURGE`; restore uses `/XC /XN /XO` and a new folder by default; a destination and a source that contain each other are refused. | Pester · ⏳ VM |
| 92 | **A tampered report** in the shared folder attacks whoever opens `fleet.html` (XSS) | Every value HTML-encoded, CSS classes from a fixed table, CSP without scripts, 1 MB limit, wrong format skipped, file names cleaned. | Pester |
| 93 | **The weekly task becomes a silent installer or runs elevated** | Registered with `RunLevel Limited` as the user; its arguments are `check -Notify` only; it never updates. Notification text is XML-escaped. | Pester · ⏳ VM |
| 94 | **The DNS journal is edited** so `reset` points the PC at another DNS server | Saved servers must parse as IP addresses; DoH entries are only restored or removed for the three known providers; the change needs an elevated prompt. Refused on domain PCs. | Pester |
| 95 | **The assistant runs a backup, changes DNS or updates apps** on prompt injection | `backup_run` is T1 (preview and confirmation) and only copies to the destination the user set. DNS, app updates, restores and backup settings are not tools. Host names for `network_test` are checked and limited to 5. | pytest |
| 96 | **A third-party module** (`Microsoft.WinGet.Client`) is installed from the PowerShell Gallery | Installed only on `guilda apps setup`, for the current user, from Microsoft's own module. Not bundled. | review |
| 97 | **The PC panel passes a crafted startup app name** to pwsh | The shell starts pwsh with an argument list (no command line), refuses names with a leading `-` or control characters, and cannot toggle protected entries. | xUnit |

### Residual risks (final ISO)

- The profile menu waits at the desktop for a choice. If it is closed, nothing is applied until it is
  run again (`Select-GuildaProfile.ps1`).
- rc.1 and rc.2 are not code-signed: the builder can only check the zip against `SHA256SUMS` from the same
  release. The build attestation is checked by hand (`gh attestation verify`).
- The bundle and the Python installer stay in `%ProgramData%\GuildaOS\setup` after installing (so the
  install can be repeated). They are checked again by `Install-GuildaOS.ps1` before any use.
- Python's full installer is deprecated and ends with 3.15. Moving to the install manager is on the
  ROADMAP.

### Residual risks (supply chain)

- The build back end of our own wheels (`setuptools`) and the CI test tools are not hash-pinned.
- NuGet locks are checked on Windows only by CI and the release build (ADR-0020).
- Lock refreshes are manual. A scheduled `pip-audit` is on the ROADMAP.


See [`docs/verification/2026-12-w5.md`](../verification/2026-12-w5.md),
[`docs/verification/2026-12-w6.md`](../verification/2026-12-w6.md),
[`docs/verification/2026-12-w6b.md`](../verification/2026-12-w6b.md),
[`docs/verification/2026-12-w7.md`](../verification/2026-12-w7.md),
[`docs/verification/2026-12-w8.md`](../verification/2026-12-w8.md),
[`docs/verification/2026-12-w9.md`](../verification/2026-12-w9.md),
[`docs/verification/2026-12-w10.md`](../verification/2026-12-w10.md) and
[`docs/verification/2026-12-supply-chain.md`](../verification/2026-12-supply-chain.md),
[`docs/verification/2026-12-w11.md`](../verification/2026-12-w11.md) and
[`docs/verification/2026-12-w12.md`](../verification/2026-12-w12.md).
