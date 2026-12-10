---
name: guilda-undo
description: Review and undo changes the GuildaOS assistant made on this PC, both files in the user's profile and system changes through GuildaPrivSvc. Use when the owner asks what was changed, or wants a change reverted.
---
<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Reviewing and undoing changes

- **System changes:** `mcp__guilda__system_changes` lists them with their id and status. To revert
  one, the owner runs `guilda undo --system <id>`. It asks for confirmation in GuildaPrivSvc's dialog.
  An entry can only be undone if the system is still exactly as the change left it; if it says
  `conflict`, explain what changed since and let the owner decide.
- **File changes** (made with `fs_write`): `guilda undo --list` shows them, and `guilda undo` (or
  `guilda undo <id>`) restores the previous file.
- Run these commands only when the owner asks you to. Show the list first and say which entry you
  are going to undo.
- Changes made outside GuildaOS (by hand, by an installer, by you with a shell command) are not in
  these journals. Say so instead of guessing what to reverse.
