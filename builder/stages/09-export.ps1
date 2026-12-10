# SPDX-License-Identifier: GPL-3.0-or-later
# Stage 09 - export: commit and unmount the image, then export the chosen edition alone into a new
# install.wim (smaller, and Setup offers only that edition).
[CmdletBinding()]
param([Parameter(Mandatory)][hashtable]$Context)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Dismount-GuildaWim -MountDir $Context.MountDir -Save -Confirm:$false
$Context.Mounted = $false

$wim = $Context.InstallWim
$tmp = Join-Path (Split-Path -Parent $wim) 'install.guilda.wim'
if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force }
Export-GuildaWimImage -SourceImagePath $wim -SourceIndex $Context.ImageIndex -DestinationImagePath $tmp -Confirm:$false
Remove-Item -LiteralPath $wim -Force
Move-Item -LiteralPath $tmp -Destination $wim
$Context.ImageIndex = 1
$sizeGB = [math]::Round((Get-Item -LiteralPath $wim).Length / 1GB, 2)

@{ Status = 'Done'; Message = "install.wim exported ($sizeGB GB, one edition)"; Data = @{ installWimGB = $sizeGB } }
