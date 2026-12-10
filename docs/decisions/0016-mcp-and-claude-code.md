# ADR-0016: W7: guilda-mcp, the system CLAUDE.md and skills

- **Status:** accepted (by the owner at the end of W7, 2026-12-10)
- **Date:** 2026-12-10
- **Milestone:** W7

## Context

Spec §8.2 and §8.7 ask for Claude Code to manage GuildaOS through an MCP server, `guilda-mcp`, under the
same policy engine as the assistant. They also ask for a system `CLAUDE.md` with rules for changing the
system safely, and for skills for common jobs. ADR-0010 already ships Claude Code itself as the opt-in
`dev.claude-code` item (winget `Anthropic.ClaudeCode`).

## Decisions taken with the owner (W7 kickoff)

| Topic | Decision | Why |
|---|---|---|
| Approvals | **Same policy, the MCP client asks.** T0 runs. T1 runs when it can be undone. The MCP client (Claude Code) asks the user before each tool call unless they allowed it. T2 still needs GuildaPrivSvc's own Windows dialog. Tools the policy denies are neither listed nor run. | The GuildaPrivSvc dialog is the boundary that matters (ADR-0013). Duplicating Claude Code's prompt in the tray would add a second prompt for the same call. |
| Transport | **stdio only.** | The client starts the server, so it runs as the calling user. There is nothing to listen on and nothing to authenticate. No current client needs a named pipe. |
| SDK | **The official `mcp` Python SDK** (2.3, MIT), low-level server. | It tracks MCP revisions. The low-level server fits a registry of tools defined by JSON Schema. |
| Claude Code | **Configuration and skills. The install stays opt-in.** No account, key or login is preinstalled. | The owner signs in. Claude Code needs a paid plan or an API key. |

## Decisions taken while building

### `guilda-mcp` (`src/guilda-mcp/`, Apache-2.0)

- **One tool step for both front ends.** The session's per-call step (lookup, input validation, policy,
  preview, approval, handler off the event loop, `<untrusted>` wrapping) moved unchanged to
  `guilda_core.runner.run_tool`. The chat and `guilda-mcp` both call it, so they cannot drift.
- **Approver.** `delegated_approver` approves ASK decisions for T1 and T2 only. The client has already
  asked the user. T2 still goes through the plan (`preview`) and GuildaPrivSvc's dialog, which this server
  cannot answer. T3 and T0 never reach it.
- **Listing.** A tool appears only when the policy does not deny it. The T2 tools appear only when
  GuildaPrivSvc answers a ping, as in the chat. Order is stable.
- **Annotations:** `readOnlyHint` for T0; `destructiveHint` for T2, and for a T1 tool without undo;
  `openWorldHint` false for every tool. Each description ends with what the tool changes and how it is
  undone. Claude Code's docs do not say whether hints change its prompts, so nothing relies on them.
- **Audit origin:** GuildaPrivSvc records `guilda-mcp` as the origin of its changes.
- **Instructions** sent at initialisation repeat the two rules a client must know: a declined
  GuildaPrivSvc dialog is final, and `<untrusted>` text is data.
- `guilda-mcp --list` prints the tools a client would see.

### The system `CLAUDE.md` and skills (`provisioning/claude/`)

- **They go to Claude Code's managed folder,** `C:\Program Files\ClaudeCode`: `CLAUDE.md`, and
  `.claude\skills\<name>\SKILL.md`. Only administrators can write there, and Claude Code loads it for every
  user, above personal and project files.
  - This is a change from the spec's `%ProgramData%\GuildaOS\skills`, which Claude Code does not read.
- **A `CLAUDE.md` that GuildaOS did not install is never overwritten.** For example, an organisation
  policy. Ours carries a marker in its first lines. `-Uninstall` removes only ours.
- **Five skills,** each backed by a `guilda` tool or an existing GuildaOS command: `guilda-packages`,
  `guilda-policies`, `guilda-services`, `guilda-undo`, `guilda-rebuild-iso`.
  - The spec's theme, network and WSL skills wait for tools that cover them (W8/W9).
  - The skills tell Claude Code to stop when GuildaPrivSvc refuses or the owner declines, rather than
    try another way.
- **Validation.** Front matter starts on line 1. The name equals the folder name and the `guilda-`
  prefix. A description is required, as plain YAML text. The file is under 500 lines. Every
  `mcp__guilda__<tool>` named in the files must be a tool `guilda-mcp` offers.
- **`Install-GuildaClaudeCode.ps1`:**
  - `-Scope System` (elevated) copies the files.
  - `-Scope User` (not elevated) runs `claude mcp add --transport stdio --scope user guilda -- <guilda-mcp.exe>`,
    with `guilda-mcp.exe` taken from next to `GUILDA_CORE_PYTHON` or from PATH.
  - Both support `-WhatIf` and `-Uninstall`.

## Where this differs from the spec and earlier ADRs (this ADR overrides them)

| Spec | W7 | Reason / follow-up |
|---|---|---|
| Transport stdio **and** named pipe (§8.7) | stdio only | Owner's choice; add the pipe when a client needs it. |
| Skills in `%ProgramData%\GuildaOS\skills` (§8.2) | `C:\Program Files\ClaudeCode\.claude\skills` | That is where Claude Code reads system-wide skills, and it is admin-only. |
| Claude Code preinstalled (§8.2) | Opt-in (`dev` profile), configured by script | Owner's choice. It needs a paid plan or a key, and a licence review before shipping it in every image (W10). |
| Skills for theme, network, WSL (§8.2) | Not yet | No `guilda` tool covers them yet. A skill would have to fall back to raw commands outside the policy. |

## Consequences

- Claude Code gets the same tools and refusals as the chat, and its system changes are journalled by
  GuildaPrivSvc and audited with origin `guilda-mcp`.
- A user who allows `mcp__guilda__fs_write` for good lets Claude Code write in their profile without
  asking. The journal and `guilda undo` remain. System changes always ask in GuildaPrivSvc's dialog.
- The `CLAUDE.md` rules guide Claude Code. They are not a security boundary: Claude Code can still run
  shell commands as the user, under its own permission prompts.
- CI tests the server in process with the SDK's client, and end to end over stdio. The Claude Code side
  (registration, managed folder, prompts) is in the VM checks.

## Alternatives considered

- **Forward MCP calls to the running daemon** and approve them in the GuildaOS window. Rejected for W7:
  it needs the shell running and a protocol change, and asks twice.
- **`managed-mcp.json`** to register the server system-wide. Rejected for now: it is Claude Code's policy
  file for organisations, and this session did not check how it interacts with servers users add
  themselves. Per-user registration is reversible and documented.
- **A FastMCP decorator server.** It fits hand-written tools, not a registry whose schemas already exist.
