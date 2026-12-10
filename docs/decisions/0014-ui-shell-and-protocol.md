# ADR-0014: The W6 UI: daemon, protocol v1, WinUI 3 shell and the GuildaAI module

- **Status:** proposed (to be confirmed by the owner at the end of W6)
- **Date:** 2026-12-10
- **Milestone:** W6

## Context

ADR-0003 chose two UIs (WinUI 3 and Tauri 2) as thin clients of `guilda-core` over JSON-RPC on a
per-user named pipe. Spec §8.6 lists what the UI must offer: a chat reachable from any app, a tray
icon, a global shortcut, toasts, approve/reject/undo, an Explorer menu, and a PowerShell module with
Ctrl+G. The W6 acceptance criterion (spec §11) is: "chat reachable from any app; approve, reject and
undo from the UI".

## Decisions taken with the owner (W6 kickoff)

| Topic | Decision | Why |
|---|---|---|
| Scope | **Core + WinUI + PowerShell.** That covers the daemon, the protocol and its conformance suite, the WinUI 3 shell (chat, tray, Ctrl+Alt+Space, approve/reject/undo, toasts) and the `GuildaAI` module. **Tauri and the Explorer menu move to W6b.** | Gets the acceptance criterion with one UI done well. The protocol and its conformance suite are what Tauri needs later. |
| Daemon lifetime | **Started by the tray.** The shell starts at logon (HKCU `Run`), launches `guilda-core` as a child, restarts it if it dies, and stops it on exit. The CLI keeps working without it. | No service and no scheduled task for a per-user process. One owner for its lifetime. |
| Python runtime | **A venv for now.** The embedded runtime under `%ProgramFiles%\GuildaOS\runtime` comes in W10. | The packaging is W10 work. The shell already looks there first. |
| History | **Local, DPAPI-encrypted.** One file per conversation in `%LOCALAPPDATA%\GuildaOS\history`. Each one can be deleted, everything can be deleted at once, and a private chat is never written. | Conversations can hold personal data. DPAPI ties them to the user's Windows logon, with no key to manage. |

## Decisions taken while building

### Protocol v1 (`src/guilda-core/protocol/`, Apache-2.0)

- **JSON-RPC 2.0 framed as NDJSON:** one compact JSON object per line, UTF-8, at most 1 MiB per line.
  Simpler to debug than length prefixes, and every JSON encoder produces it.
- **Methods:** `initialize`, `session.open`, `session.close`, `session.send`, `turn.cancel`,
  `approval.respond`, `history.list`, `history.delete`, `undo.list`, `undo.apply`, `shutdown`.
- **Notifications:**
  - `turn.text`, `turn.provider_switched`
  - `turn.tool_started`, `turn.tool_finished`
  - `approval.requested`, `approval.closed`
  - `turn.completed`, `turn.failed`
- **Errors:** the JSON-RPC codes plus -32001 to -32007 (unknown session, busy, provider, privsvc, not
  found, not initialised, unsupported protocol).
- **The schema is JSON Schema 2020-12** (`guilda-core.schema.json`). **Conformance vectors**
  (`conformance/*.json`) are scripted conversations. Each one names the scripted provider and tools,
  what the client sends and what the server must answer. Three test suites run the same vectors:
  - the Python server tests;
  - the C# client library tests, against the real Python daemon;
  - later, Tauri.
- **Approvals are a round trip.** The daemon sends `approval.requested` and waits for
  `approval.respond`. `approval.closed` is sent with one outcome: approved, rejected, expired (after
  300 s), or cancelled (the turn was cancelled or the client left).
  - **A client that disconnects rejects all its pending approvals.**
  - A T2 approval in the UI is still followed by GuildaPrivSvc's own dialog (ADR-0013).

### The daemon (`guilda_core.server`)

- **Transports:**
  - Windows: `\\.\pipe\guilda-core-<SID>` with DACL `D:P(A;;GA;;;<user SID>)`, the flags
    `FILE_FLAG_FIRST_PIPE_INSTANCE` and `PIPE_REJECT_REMOTE_CLIENTS`, and overlapped I/O.
  - Everywhere: `--stdio`, used by the tests and by Linux.
  - If another process already created the pipe name, the daemon refuses to start instead of sharing
    it.
- **Requests run concurrently,** and one connection can drive several sessions. A turn starts only
  after the `session.send` response has been written, so a client always sees the response before
  the turn's first notification.
- **A failed turn leaves no half-written history:** the conversation goes back to where it was before
  the turn.

### The WinUI 3 shell (`src/guilda-ui/winui/`)

- **Two projects:**
  - `Guilda.Ui.Client` (net10.0) is the protocol client, the chat view model, the hotkey parser and
    the daemon restart policy. It is built and tested on any OS, with a 90% coverage gate, and runs
    the conformance vectors.
  - `Guilda.Ui.Shell` (WinUI 3) is the Windows-only host.
- **Windows App SDK 2.7.2, unpackaged and self-contained** (`WindowsPackageType=None`,
  `WindowsAppSDKSelfContained=true`): there is no MSIX and no runtime installer.
- **Tray and global shortcut** use a hidden Win32 window: `Shell_NotifyIcon` with version 4 and
  `RegisterHotKey` with `MOD_NOREPEAT`.
  - The default shortcut is **Ctrl+Alt+Space**, set by `ui.hotkey` in `core.toml`.
  - Shortcuts with the Windows key and F12 are refused, because Windows reserves them. A shortcut
    must include Ctrl or Alt.
- **Daemon trust.** Before the shell uses the pipe, it checks that the server process is the one it
  started (`GetNamedPipeServerProcessId`) and that its token belongs to the same user.
  - Restarts wait 1, 2, 5, 10 and then 30 s.
  - After more than 5 crashes in 5 minutes the shell gives up and says so.
- **Python is found in this order:** `GUILDA_CORE_PYTHON`, then
  `%ProgramFiles%\GuildaOS\runtime\pythonw.exe`, then `pythonw.exe` on PATH (absolute entries only).
  The shell runs it as `-P -m guilda_core.server --pipe` from `%LOCALAPPDATA%\GuildaOS`, so the
  current folder is never on `sys.path`.
- **Toasts** (`AppNotificationManager`) say an approval is waiting when the chat window is hidden.
  Clicking one opens the window.
- **Single instance:** a `Local\GuildaOS.Shell` mutex. A second start just shows the window.
- **Bindings use `{Binding}`, not `x:Bind`.** The XAML compiler could not resolve x:Bind paths on the
  plain .NET view-model types from `Guilda.Ui.Client` (verification log). The view model raises
  `PropertyChanged` either way.
- **UI strings are English only for now.** They will be localised with the installer (W10).

### Terminal (`src/guilda-pwsh/GuildaAI/`, `guilda suggest`)

- `guilda suggest` asks for **one PowerShell command line**, with **no tools**: the model cannot run
  anything.
  - When there is no safe command, it answers with a `#` line and exit code 3.
  - `--explain` explains an error read from stdin. The error text is wrapped as untrusted input.
- **Ctrl+G** (PSReadLine) replaces the typed request with the suggested command. **It never presses
  Enter:** the user reads the command and decides. On an empty line it explains the last error.
- `Install-GuildaTerminalProfile` writes a **Windows Terminal JSON fragment** (a GuildaOS profile that
  loads the module) under the user's `Fragments` folder. It does not edit `settings.json`.

## Where this differs from the spec and earlier ADRs (this ADR overrides them)

| Spec / ADR | W6 | Reason / follow-up |
|---|---|---|
| Tauri chat window and `ui.frontend` selection (ADR-0003) | Only WinUI exists. `ui.frontend` is validated but not acted on. | Owner's choice. W6b. |
| Explorer context menu, `IExplorerCommand` + sparse MSIX (ADR-0003, §8.6) | Not implemented | W6b. It needs signing to be decided (see ADR-0013). |
| `guilda ui set <name>` (ADR-0003) | Not implemented | Comes with Tauri (W6b). |
| Attachments and dictation (§8.6) | Not implemented | W6b. Attachments need a protocol addition (protocol v1.1, backwards compatible). |
| The CLI as a client of the daemon | The CLI still runs its own session in-process | Keeps the CLI usable without the shell. It can become a daemon client later without protocol changes. |
| Event Log channel (§3.2, deferred from W5) | Still the hash-chained file | It needs a manifest and installer support: W10. |
| Embedded Python runtime | A venv, found by `GUILDA_CORE_PYTHON` or PATH | Owner's choice. W10. |

## Consequences

- Any UI that passes the conformance vectors can replace the WinUI shell.
- The shell carries its own Windows App SDK runtime (self-contained), which makes it larger. It would be
  smaller as a framework-dependent build, but that needs the runtime installer (W10 can decide).
- The WinUI shell cannot be built on Linux (the XAML compiler is a Windows executable). CI builds it on
  the Windows runner; its logic lives in `Guilda.Ui.Client`, which is tested everywhere.
- Nothing on screen runs elevated. Elevated apps cannot receive app notifications, and the shell never
  needs them to.

## Alternatives considered

- **Length-prefixed frames, as GuildaPrivSvc uses.** NDJSON is easier for third-party clients and for
  debugging. The 1 MiB line limit keeps the same protection against huge messages.
- **A Windows service or scheduled task for the daemon.** Rejected: the daemon is per user and has no
  privileges, so the shell that needs it can own it.
- **A packaged (MSIX) shell.** It would give app identity for toasts and the Explorer menu. It needs
  signing, which W10 decides. Unpackaged apps can show toasts with the Windows App SDK.
- **Running the suggested command automatically.** Rejected: model output in the terminal is always
  reviewed by the user first.
