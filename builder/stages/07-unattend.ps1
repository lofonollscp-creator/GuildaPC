# SPDX-License-Identifier: GPL-3.0-or-later
# Stage 07 - unattend: write autounattend.xml at the root of the media (W1 generator), adding the
# FirstLogonCommands that install PowerShell 7, then (with a release bundle) Python and GuildaOS, then
# apply the first-logon profile.
# The password is Base64-encoded in that file (NOT encrypted): the ISO must stay on this machine.
[CmdletBinding()]
param([Parameter(Mandatory)][hashtable]$Context)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not $Context['Unattend']) {
    $more = if ($Context['BundleDir']) { ', and install GuildaOS with %ProgramData%\GuildaOS\setup\bundle\Install-GuildaOS.ps1' } else { '' }
    return @{ Status = 'Skipped'; Message = "Interactive install: no autounattend.xml. After installing, run provisioning\Invoke-GuildaProvision.ps1 from %ProgramData%\GuildaOS\layer$more." }
}
$params = @{} + $Context.Unattend
$params.ImageName = $Context.ImageName
$first = @{ ProfileName = [string]$Context['FirstLogonProfile'] }
if ($Context['BundleDir']) {
    $first.BundleComponent = @($Context.BundleComponents -split ',')
    $first.Member = $Context.Unattend.UserName
    if ('Runtime' -in $first.BundleComponent -and $Context['PythonInstallerPath']) { $first.PythonInstaller = Split-Path -Leaf $Context.PythonInstallerPath }
}
if ($first.ProfileName -or $first['BundleComponent']) { $params.FirstLogonCommand = @(Get-GuildaFirstLogonCommand @first) }
$xml = New-GuildaUnattendXml @params
$path = Join-Path $Context.ExtractDir 'autounattend.xml'
[IO.File]::WriteAllText($path, $xml, [Text.UTF8Encoding]::new($false))
$Context.HasUnattend = $true
Write-GuildaLog -Level Warning -Component builder -Message 'The ISO will contain autounattend.xml with the account password Base64-encoded (not encrypted). Keep it local and delete it when done.'
if ($Context.Unattend['DiskMode'] -eq 'WipeDisk0') { Write-GuildaLog -Level Warning -Component builder -Message 'This ISO ERASES disk 0 without asking. Use it only in a VM.' }

@{ Status = 'Done'; Message = "autounattend.xml for '$($Context.Unattend.UserName)' ($($Context.Unattend['DiskMode'] ?? 'Interactive') disk mode)"
    Data = @{ user = $Context.Unattend.UserName; diskMode = ($Context.Unattend['DiskMode'] ?? 'Interactive'); firstLogonProfile = $Context['FirstLogonProfile']; bundle = $Context['BundleVersion'] } }
