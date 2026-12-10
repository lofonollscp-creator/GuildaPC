# ADR-0003: Two interchangeable UIs — WinUI 3 and Tauri 2

- **Status:** accepted (owner choice, 2026-12-10)
- **Date:** 2026-12-10
- **Milestone:** W0 (implemented in W6)

## Context

The spec proposed WinUI 3, with Tauri 2 as the alternative. The owner asked for **both**, with the
user able to choose inside the platform, so that each case gets the best tool. A Tauri UI can also be
shared with the Linux edition of GuildaOS.

## Decision

1. **`guilda-core` is the only brain.** UIs are thin clients of one stable, versioned protocol:
   **JSON-RPC 2.0 over a per-user named pipe** (`\\.\pipe\guilda-core-<SID>`, DACL limited to the
   user), with streaming notifications for tokens, tool calls and approval requests. The protocol
   schema lives in `src/guilda-core/protocol/` and is tested with a conformance suite that **both** UIs must pass.
2. Two front-ends under `src/guilda-ui/`:
   - `winui/` — WinUI 3 / Windows App SDK (C#). Owns what needs deep shell integration: the
     **tray icon**, the **global hotkey**, the **Explorer context menu** (`IExplorerCommand` +
     sparse MSIX package) and toast notifications.
   - `tauri/` — Tauri 2 (Rust + TypeScript). The cross-platform **chat window**, shared with the
     Linux edition.
3. **Selection**: `ui.frontend = "winui" | "tauri"` in `core.toml` (user-level), changeable from
   either UI's settings and from `guilda ui set <name>`. The WinUI shell host (tray, hotkey, Explorer
   menu) always runs, because only it can do that integration well, and it opens whichever chat
   window is selected.
4. Feature parity is enforced by the protocol conformance tests, not by duplicating logic: approve,
   reject and undo, model/provider switch, history, attachments.

## Consequences

- More build surface: .NET + Rust toolchains in CI (Windows runners).
- The protocol must be stable early (W4), before either UI exists.
- Licensing: both UIs are GPL-3.0-or-later (ADR-0005). The protocol schema is Apache-2.0 so
  third-party clients can implement it.

## Alternatives considered

- **WinUI 3 only.** Best integration, but no reuse with the Linux edition.
- **Tauri 2 only.** Weaker tray, hotkey and Explorer integration on Windows.
