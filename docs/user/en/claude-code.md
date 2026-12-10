# Claude Code on GuildaOS (W7)

[Claude Code](https://code.claude.com/docs) can look after your PC through **guilda-mcp**: the same tools,
rules and undo as the GuildaOS assistant. GuildaOS also gives Claude Code a set of rules (a system
`CLAUDE.md`) and five skills for common jobs.

> Try it in the test VM first ([guide](test-vm.md)).

## What Claude Code gets

| Tool (`mcp__guilda__...`) | What it does | Asks you? |
|---|---|---|
| `fs_read`, `fs_list`, `fs_search`, `system_info` | Read files and folders, system information | Claude Code asks unless you allowed it |
| `fs_write` | Create or replace a text file in your profile | Claude Code asks; `guilda undo` reverts it |
| `system_service`, `system_policy`, `system_package` | Services, machine policies, apps (only when GuildaPrivSvc is installed) | Claude Code asks, **and** GuildaPrivSvc shows its own window with the exact change |
| `system_changes` | List recent system changes | Claude Code asks unless you allowed it |

Changes GuildaOS never automates (Defender, firewall, boot, disks, accounts...) are not offered at all.
See [system changes](system-changes.md).

Skills: `guilda-packages`, `guilda-policies`, `guilda-services`, `guilda-undo`, `guilda-rebuild-iso`.
Claude Code uses them on its own when your request matches, or you can call one with `/guilda-packages`.

## Set it up

1. Install Claude Code: it is in the `dev` profile ([software](software.md)), or
   `winget install Anthropic.ClaudeCode`. Run `claude` once and sign in. You need a Claude Pro, Max, Team
   or Enterprise plan, or an Anthropic Console account. GuildaOS does not store any account or key.
2. Install guilda-mcp in the same Python environment as the assistant:

   ```powershell
   pip install -e src/guilda-mcp
   ```

3. Install the rules and skills for every user, from an **elevated** PowerShell 7:

   ```powershell
   .\provisioning\claude\Install-GuildaClaudeCode.ps1 -Scope System -WhatIf
   .\provisioning\claude\Install-GuildaClaudeCode.ps1 -Scope System
   ```

   They go to `C:\Program Files\ClaudeCode`, which only administrators can change. If that folder
   already has a `CLAUDE.md` from your organisation, the script stops and leaves it alone.

4. Register guilda-mcp for yourself, from a normal (not elevated) PowerShell:

   ```powershell
   .\provisioning\claude\Install-GuildaClaudeCode.ps1 -Scope User
   ```

5. In Claude Code, `/mcp` shows `guilda` and its tools, and typing `/guilda` lists the skills.

To remove them, run the same commands with `-Uninstall`.

## Allowing tools

Claude Code asks before each tool call. To stop it asking for the read-only tools, add them to your
allow list in `%USERPROFILE%\.claude\settings.json`:

```json
{ "permissions": { "allow": ["mcp__guilda__fs_read", "mcp__guilda__fs_list", "mcp__guilda__fs_search", "mcp__guilda__system_info", "mcp__guilda__system_changes"] } }
```

Think twice before allowing `fs_write` or the `system_*` tools for good. System changes still show the
GuildaPrivSvc window every time.

## Good to know

- `guilda-mcp --list` shows the tools Claude Code will see.
- Claude Code's system changes appear in `guilda undo --list --system` like any other, and GuildaPrivSvc's
  audit log records them with origin `guilda-mcp`.
- The system `CLAUDE.md` guides Claude Code, but it is not a lock: Claude Code can still run commands as
  you, after asking. Read what it proposes.
- Claude Desktop and other MCP clients can use guilda-mcp too: register `guilda-mcp` as a stdio server.
