# SPDX-License-Identifier: GPL-3.0-or-later
# Stage 01 - verify: read-only checks before anything is written.
# Elevation, free space, Windows ADK oscdimg, the ISO's SHA-256 against Microsoft's published hash,
# the update manifest and, if a first-logon profile is requested, the PowerShell 7 MSI signature.
# (Run by Invoke-GuildaBuild inside the Guilda.Builder module; no #Requires on purpose.)
[CmdletBinding()]
param([Parameter(Mandatory)][hashtable]$Context)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not (Test-GuildaIsAdministrator)) { throw 'The builder needs an elevated PowerShell 7 session (DISM).' }

$free = Get-GuildaFreeSpaceGB -Path $Context.WorkDir
if ($free -lt $Context.MinFreeGB) { throw "Only $free GB free for $($Context.WorkDir); the build needs at least $($Context.MinFreeGB) GB." }

$oscdimg = Find-GuildaOscdimg -AdkRoot $Context['AdkRoot']
if (-not $oscdimg) {
    throw 'oscdimg.exe not found. Install the Windows ADK with only the "Deployment Tools" feature (https://learn.microsoft.com/windows-hardware/get-started/adk-install), or pass -AdkRoot.'
}
$Context.OscdimgPath = $oscdimg

# Never skipped in the builder: only official, untouched media are used as input.
$iso = Assert-GuildaIsoHash -Path $Context.IsoPath -ExpectedSha256 $Context['ExpectedSha256'] -ManifestPath $Context.IsoManifestPath -Component builder
$Context.IsoSha256 = $iso.Sha256

$updates = 0
if ($Context['UpdatesManifestPath'] -and (Test-Path -LiteralPath $Context.UpdatesManifestPath)) {
    $m = Get-GuildaUpdateManifest -Path $Context.UpdatesManifestPath
    $updates = @($m.updates | Where-Object { $_ -and $_.windowsVersion -eq $Context.WindowsVersion }).Count
}

if ($Context['FirstLogonProfile']) {
    if (-not $Context['PowerShellMsiPath'] -or -not (Test-Path -LiteralPath $Context.PowerShellMsiPath -PathType Leaf)) {
        throw 'A first-logon profile needs the PowerShell 7 x64 MSI: download it from https://github.com/PowerShell/PowerShell/releases and pass -PowerShellMsiPath (or use -FirstLogonProfile "" to skip).'
    }
    if (-not (Test-GuildaMicrosoftSignature -Path $Context.PowerShellMsiPath)) { throw "$($Context.PowerShellMsiPath) is not signed by Microsoft." }
}

@{ Status = 'Done'; Message = "ISO verified ($($iso.Sha256)), $free GB free, $updates update(s) for $($Context.WindowsVersion)"
    Data = @{ isoSha256 = $iso.Sha256; freeGB = $free; oscdimg = $oscdimg; updates = $updates } }
