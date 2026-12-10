# SPDX-License-Identifier: GPL-3.0-or-later
# Stage 06 - inject: copy the GuildaOS layer into the image.
#   %ProgramData%\GuildaOS\layer\provisioning   the provisioning engine and profiles
#   %ProgramData%\GuildaOS\layer\tools\common   its shared helpers
#   %ProgramData%\GuildaOS\setup\PowerShell-x64.msi   (only with a first-logon profile)
#   %ProgramData%\GuildaOS\layer\build.json     what was built from what
# Drivers from -DriverPath (builder/drivers) are added with Add-WindowsDriver.
# The profile itself runs at the first sign-in (FirstLogonCommands, stage 07): it needs a user,
# and SetupComplete.cmd is skipped by Windows when an OEM product key is used.
[CmdletBinding()]
param([Parameter(Mandatory)][hashtable]$Context)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$guilda = Join-Path $Context.MountDir 'ProgramData/GuildaOS'
$layer = Join-Path $guilda 'layer'
foreach ($d in $layer, (Join-Path $guilda 'logs'), (Join-Path $guilda 'setup')) { $null = New-Item -ItemType Directory -Path $d -Force }

Copy-GuildaDirectory -Source (Join-Path $Context.RepoRoot 'provisioning') -Destination (Join-Path $layer 'provisioning') -Confirm:$false
Copy-GuildaDirectory -Source (Join-Path $Context.RepoRoot 'tools/common') -Destination (Join-Path $layer 'tools/common') -Confirm:$false

$msi = $null
if ($Context['FirstLogonProfile']) {
    $msi = Join-Path $guilda 'setup/PowerShell-x64.msi'
    Copy-Item -LiteralPath $Context.PowerShellMsiPath -Destination $msi -Force
}

$drivers = 0
if ($Context['DriverPath']) {
    $drivers = @(Get-ChildItem -LiteralPath $Context.DriverPath -Recurse -Filter '*.inf' -File).Count
    if ($drivers -gt 0) { Add-GuildaImageDriver -MountDir $Context.MountDir -DriverPath $Context.DriverPath -Confirm:$false }
}

[ordered]@{
    schemaVersion = 1; buildId = $Context.BuildId; gitCommit = $Context['GitCommit']; sourceIsoSha256 = $Context['IsoSha256']
    edition = $Context.ImageName; windowsVersion = $Context.WindowsVersion; firstLogonProfile = $Context['FirstLogonProfile']
    createdUtc = (Get-Date).ToUniversalTime().ToString('o')
} | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $layer 'build.json') -Encoding utf8

@{ Status = 'Done'; Message = "Layer injected$(if ($msi) { ' with the PowerShell 7 MSI' }); $drivers driver .inf file(s)"
    Data = @{ drivers = $drivers; powershellMsi = [bool]$msi } }
