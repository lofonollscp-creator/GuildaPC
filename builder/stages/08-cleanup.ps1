# SPDX-License-Identifier: GPL-3.0-or-later
# Stage 08 - cleanup: DISM /Cleanup-Image /StartComponentCleanup. Never /ResetBase (ADR-0011), so
# the integrated updates can still be uninstalled on the installed system.
[CmdletBinding()]
param([Parameter(Mandatory)][hashtable]$Context)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Invoke-GuildaComponentCleanup -MountDir $Context.MountDir -Confirm:$false
@{ Status = 'Done'; Message = 'Component store cleaned (StartComponentCleanup, no ResetBase)' }
