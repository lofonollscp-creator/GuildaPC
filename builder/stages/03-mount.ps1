# SPDX-License-Identifier: GPL-3.0-or-later
# Stage 03 - mount: mount the chosen edition of install.wim read-write.
# From here until stage 09, a failure unmounts the image with -Discard (Invoke-GuildaBuild).
[CmdletBinding()]
param([Parameter(Mandatory)][hashtable]$Context)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ((Test-Path -LiteralPath $Context.MountDir) -and (Get-ChildItem -LiteralPath $Context.MountDir -Force | Select-Object -First 1)) {
    throw "$($Context.MountDir) is not empty (an image may still be mounted). Check with Get-WindowsImage -Mounted."
}
Mount-GuildaWim -ImagePath $Context.InstallWim -Index $Context.ImageIndex -MountDir $Context.MountDir -Confirm:$false
$Context.Mounted = $true
@{ Status = 'Done'; Message = "Mounted index $($Context.ImageIndex) at $($Context.MountDir)" }
