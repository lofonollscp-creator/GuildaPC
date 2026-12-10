---
name: guilda-policies
description: Set or remove machine policies (browsers, Office and other apps) under HKLM\SOFTWARE\Policies on this GuildaOS PC through GuildaPrivSvc. Use when the owner asks to configure an app for all users, such as a browser homepage, extensions or updates of an app.
---
<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Machine policies

1. **Find the documented policy.** Use the vendor's policy reference (Chrome Enterprise, Microsoft
   Edge, Firefox `policies.json`, Office ADMX). Name the source to the owner. Do not invent values.
2. **Check the current value** first with a read-only command, for example
   `Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Google\Chrome' -ErrorAction SilentlyContinue`.
3. **Change it with `mcp__guilda__system_policy`**: `path` (under `HKLM\SOFTWARE\Policies`),
   `value_name`, `action` = `set`|`delete`, `value_type` and `data` (or `lines` for multi_string).
4. **Tell the owner** how to check it (`edge://policy`, `chrome://policy`) and how to undo it.

Rules:

- Security policies (Defender, firewall, Windows Update, SmartScreen, AppLocker, Windows Installer,
  Remote Desktop, root certificates, PowerShell, event logs) are refused by design. Do not try
  another path for them.
- Per-user settings (HKCU) are not policies: say so and suggest the app's own settings instead.
