---
name: guilda-services
description: Start or stop a Windows service, or change how it starts, on this GuildaOS PC through GuildaPrivSvc. Use when the owner asks about a service, or a diagnosis shows a stopped or misconfigured service.
---
<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Windows services

1. **Look before changing**, read-only: `Get-Service -Name <name>` and
   `Get-CimInstance Win32_Service -Filter "Name='<name>'" | Select-Object Name, State, StartMode, PathName`.
   Use the service *name*, not its display name.
2. **Explain** what the service does and what stopping or disabling it would break.
3. **Change it with `mcp__guilda__system_service`**: `name`, `action` = `start`|`stop`|`set_start`,
   and `start_type` for `set_start`.
4. **Report** the new state and the undo command.

Rules:

- Protected services (Defender, firewall, Windows Update, BitLocker, activation and Windows' core
  services) may only be started. Never suggest disabling them as a "fix" or for speed.
- "Debloat" lists from the internet are not a reason to disable a service. Ask what problem the
  owner wants to solve.
