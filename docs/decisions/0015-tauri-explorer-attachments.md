# ADR-0015: W6b: attachments (protocol 1.1), the Tauri chat window and the Explorer menu

- **Status:** accepted (by the owner at the end of W6b, 2026-12-10)
- **Date:** 2026-12-10
- **Milestone:** W6b

## Context

ADR-0014 closed W6 with the daemon, protocol v1, the WinUI 3 shell and the GuildaAI module. It moved four
items to W6b: the Tauri chat window and `ui.frontend` (ADR-0003), the Explorer menu (spec §8.6), attachments,
and `guilda ui set`. Dictation (§8.6) stays deferred.

## Decisions taken with the owner (W6b kickoff)

| Topic | Decision | Why |
|---|---|---|
| Scope | **Tauri + Explorer + attachments.** That is the Tauri window passing the conformance vectors, "Ask Guilda" in Explorer, and files in the chat through protocol 1.1. Dictation stays deferred. | Explorer's menu is only useful if the chat can receive the files. |
| Front-end stack | **Svelte 5 + TypeScript**, built with Vite and tested with Vitest. | Small bundle, runes keep the view model plain TypeScript, and the template is maintained by Tauri. |
| IPC | **The Rust side owns the pipe.** It connects to `\\.\pipe\guilda-core-<SID>`, checks who serves it, and relays to the webview through a few narrow commands and events. The webview gets no file system or shell access. | The webview renders model output, so it is the least trusted part of the window. |
| Signing | **A test certificate, VM only.** A script makes a self-signed certificate on the VM itself and trusts it there, signs the sparse package, and removes both on `-Uninstall`. Nothing is committed. Real signing comes in W10. | The menu needs a signed package. Release signing is a W10 decision (cost, certificate type). |

## Decisions taken while building

### Protocol 1.1: attachments (`src/guilda-core/protocol/`)

- **Backwards compatible.** The protocol number stays 1. `initialize` returns `features: ["attachments"]`, and
  a client only sends files to a daemon that lists the feature.
- `session.send` takes an optional `attachments: [{path}]`, at most 10 per message. **The daemon reads the
  files**, as the user, before it answers: a client only names them.
- **Limits:**
  - text files: 512 KiB (UTF-8, or UTF-16 with a BOM);
  - PNG, JPEG, GIF and WebP images: 5 MiB;
  - 20 MiB in total.
  The type comes from the content, never from the extension.
- **Refusals** answer -32008 `ATTACHMENT_REFUSED`, with `data.path` and one `data.reason`: not_absolute,
  not_found, not_a_file, too_large, too_many, binary or unreadable.
  - Device paths (`\\.\`, `//./`) are refused.
  - The file type is checked on the open handle (`fstat`), and files are opened non-blocking, so a FIFO
    or a device cannot hang the daemon.
- **What the model sees:** text arrives wrapped as `<untrusted source="file" name="...">`, the same marker
  as tool output.
  - Images go natively to Anthropic and Gemini.
  - The OpenAI-compatible providers and Mistral get a label saying the model cannot see the image.
- **History** stores attachments as base64 inside the conversation (DPAPI-encrypted like the rest), and
  `display_messages` lists their names, so a reopened chat shows them.
- **Conformance vector 07** covers sending, echo and reload, and each refusal. The Python, C# and Rust
  suites all run it.

### The Tauri chat window (`src/guilda-ui/tauri/`)

- **A Cargo workspace with two crates:**
  - `client` (`guilda-ui-client`) is the protocol client, the transports and the grants. It has no Tauri
    dependency, so it is tested on every OS. Its conformance test runs every vector against the real
    Python daemon, and checks that the window's request builders produce exactly the vectors' requests.
  - `app/src-tauri` (`guilda-chat`) is the Tauri 2 app. `app/` is the Svelte front end.
- **Transports:**
  - Windows: the user's pipe. The window refuses a pipe whose server process runs as another user
    (`GetNamedPipeServerProcessId`, then the token's user SID).
  - Elsewhere (the Linux edition): `python -P -m guilda_core.server --stdio`, from `GUILDA_PYTHON`.
- **Ten commands** (`connect`, `session_open`, `session_close`, `session_send`, `turn_cancel`,
  `approval_respond`, `history_list`, `history_delete`, `undo_apply`, `pick_files`, `take_asked`) and
  three events:
  - `guilda://notification` carries only the eight notification methods of the schema (a whitelist that
    a test compares with the schema);
  - `guilda://closed`;
  - `guilda://files`.
- **Capabilities: `core:default` only.** No `fs`, `shell`, `opener` or `dialog` permissions in the
  webview. The file picker runs on the Rust side.
- **CSP:** `default-src 'self'`, `script-src 'self'`, no `object-src`, `base-uri` or `form-action`.
  `freezePrototype` is on. Model output is rendered as text (Svelte escapes it; there is no `{@html}`).
- **Grants:** `session_send` accepts only paths this process produced from a user action: the picker, a
  drop on the window, or `--ask`.
  - A script running in the webview cannot make the daemon read a file the user did not choose.
  - Folders are never attached. They are offered as text (`Folder: <path>`) that the user can send, and
    the assistant can look inside them with its own tools.
- **Single instance** (`tauri-plugin-single-instance`): a second `guilda-chat --ask <paths>` hands its files
  to the open window.
- **The view model** (`chat.svelte.ts`) mirrors the WinUI `ChatViewModel`. Vitest runs 27 tests on it
  with a 90% coverage gate.
- **Approvals:** the shell does not toast for this window's approvals, so the window flashes its taskbar
  button (`request_user_attention`).

### `ui.frontend` and the tray shell

- The tray shell keeps owning the daemon, the tray icon and the hotkey (ADR-0014).
- With `ui.frontend = "tauri"`, and `guilda-chat.exe` installed next to the shell, the hotkey, the tray
  icon, the toasts and the menu start the Tauri window or bring it up. Otherwise the shell uses its own
  WinUI window, with a one-time notice if the Tauri exe is missing.
- **`guilda ui show | set <winui|tauri>`** edits the user's `core.toml` in place, one key only, and
  refuses layouts it cannot edit safely. The change applies when the shell next starts.

### "Ask Guilda" in Explorer (`src/guilda-ui/explorer/`, `provisioning/explorer/`)

- **An in-process COM DLL in Rust** (`guilda_explorer.dll`, windows-rs 0.101). It implements
  `IExplorerCommand` and its class factory, and exports `DllGetClassObject` and `DllCanUnloadNow`.
- **It is registered as a `com:SurrogateServer`,** so Windows runs it in `dllhost.exe`, not in Explorer.
  This is Microsoft's documented pattern for packaged context menus.
- **On click** it starts `GuildaShell.exe --ask <paths>` from its own folder.
  - The arguments are quoted by the standard library and no shell is involved.
  - At most 64 items are passed, and only file-system paths. Virtual items have none.
- **Shell forwarding:** a second `GuildaShell.exe --ask` sends the paths to the running shell with
  `WM_COPYDATA`.
  - The message carries a fixed tag, is bounded, holds absolute paths only, and lends the running shell
    the foreground.
  - The running shell gives the paths to the WinUI window, or starts `guilda-chat.exe --ask`.
- **The sparse package** (`package/AppxManifest.xml`) has:
  - `desktop4:FileExplorerContextMenus` with `desktop5:ItemType` `*` and `Directory`;
  - `uap10:AllowExternalContent`, `AppListEntry="none"`, `mediumIL` and `win32App`;
  - `runFullTrust` and `unvirtualizedResources`.
  `-ExternalLocation` is the GuildaOS program folder. The shell exe needs no `<msix>` identity element,
  because only the DLL runs under the package.
- **`Install-GuildaExplorerMenu.ps1`**, for the test VM only:
  - It refuses physical PCs, judged from `Win32_ComputerSystem`'s manufacturer and model (VBS means a
    hypervisor is present on bare metal too, so that signal is not used).
  - It creates a **non-exportable** self-signed code-signing certificate in `CurrentUser\My` and
    trusts it in `LocalMachine\TrustedPeople`. That needs elevation.
  - It packs with MakeAppx and signs with SignTool from the certificate store (no PFX file), then
    registers with `Add-AppxPackage -ExternalLocation`.
  - `-Uninstall` removes the package and both copies of the certificate. A marker in the
    certificate's friendly name ensures it removes only its own.

### Why a Rust DLL rather than a .NET COM server

The research for W6b could not confirm two things: that a .NET source-generated COM *exe* server works
for `IExplorerCommand` (`-Embedding` activation and marshalling), and its start-up cost on every
right-click. The surrogate DLL is the documented route, and PowerToys and VS Code ship their menus this
way. Rust is already in the W6b stack, and windows-rs generates the COM vtables. The DLL holds no state
and parses no content: it only reads the selected paths and starts the shell.

## Where this differs from the spec and earlier ADRs (this ADR overrides them)

| Spec / ADR | W6b | Reason / follow-up |
|---|---|---|
| Dictation (§8.6) | Not implemented | Owner's choice. It needs a speech provider decision (local vs cloud). |
| Explorer menu signed for everyone (§8.6) | Signed with a VM-only test certificate | Owner's choice. Release signing is W10. |
| Tauri app packaging (ADR-0003) | `cargo build` / `tauri build` output, no installer (`bundle.active = false`) | The installer is W10. The tray shell looks for `guilda-chat.exe` next to itself. |
| `ui.frontend` switches at once | It applies at the next shell start | The daemon reads `core.toml` at start. A live reload is not worth it for a rare setting. |

## Consequences

- Three clients (Python tests, C#, Rust) run the same vectors, so protocol drift shows up in CI.
- CI needs Node 22, Rust (clippy, rustfmt) and, on Linux, the WebKitGTK headers to build the Tauri app.
  The first build of a fresh cache takes a few minutes.
- The Explorer menu cannot be tested in CI: it needs a desktop session, Explorer and a signed package.
  Its pure parts (manifest, version, VM guard, arguments) are unit-tested, and the rest is listed as
  VM checks in `docs/verification/2026-12-w6b.md`.
- A same-user process can send `WM_COPYDATA` to the shell and queue files in the chat. It gains nothing
  it could not read itself, and nothing is sent until the user presses Send (threat model).

## Alternatives considered

- **The webview talking to the pipe** (a plugin exposing raw JSON-RPC). Rejected: every method would
  be reachable from a compromised page.
- **Tauri's `fs` and `dialog` plugins in the webview.** Rejected for the same reason. The picker runs on
  the Rust side and only its results are granted.
- **A classic `IContextMenu` shell extension registered in HKCU.** It would only appear under "Show more
  options" in Windows 11, and it loads into Explorer itself.
- **Attachments as bytes in the protocol.** Rejected: the 1 MiB line limit would need raising, and a
  client could hand the daemon content that is not on the user's disk. The daemon reads the files as the
  user.
