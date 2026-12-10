---
name: guilda-packages
description: Install, uninstall or update Windows applications on this GuildaOS PC with winget through GuildaPrivSvc. Use when the owner asks to install, remove or update a program.
---
<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Installing and removing applications

1. **Find the exact winget id.** Run `winget search "<name>" --source winget` (read-only) and pick the
   id whose publisher matches what the owner wants. If two look plausible, ask. Never guess an id:
   a wrong id installs someone else's software.
2. **Install or uninstall with `mcp__guilda__system_package`** (`package_id`, `action` =
   `install`|`uninstall`, optional `version`). GuildaPrivSvc shows the owner its own dialog; wait for it.
3. **Report** what changed and the undo command it returned (`guilda undo --system <entry>`).

Rules:

- Use only the `winget` source. Do not add sources, and do not download installers from websites.
- Some packages are protected and cannot be uninstalled (App Installer, WebView2, Edge, PowerShell,
  Terminal, the VC++ runtime, .NET). If the service refuses, explain why instead of working around it.
- `winget upgrade` with no arguments only lists updates; it is fine to run. Upgrading one package is
  an `install` of that id through the tool.
