# SPDX-License-Identifier: GPL-3.0-or-later
# Stage 10 - iso: hybrid BIOS + UEFI ISO with oscdimg, using the boot files of the original media
# untouched (the signed boot manager is never modified: Secure Boot keeps working). Writes the
# ISO's SHA-256 next to it. The ISO is for this machine only: never publish or share it (ADR-0002).
[CmdletBinding()]
param([Parameter(Mandatory)][hashtable]$Context)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $Context.OutputDir)) { $null = New-Item -ItemType Directory -Path $Context.OutputDir -Force }
$name = "GuildaOS-$($Context.WindowsVersion)-$($Context.BuildId).iso"
$iso = Join-Path $Context.OutputDir $name
if (Test-Path -LiteralPath $iso) { throw "$iso already exists." }

$arguments = Get-GuildaOscdimgArgument -SourceDir $Context.ExtractDir -IsoPath $iso -Label $Context.Label -NoPrompt:([bool]$Context['NoBootPrompt'])
Invoke-GuildaOscdimg -OscdimgPath $Context.OscdimgPath -ArgumentList $arguments -Confirm:$false
if (-not (Test-Path -LiteralPath $iso)) { throw "oscdimg reported success but $iso does not exist." }

$sha = (Get-FileHash -LiteralPath $iso -Algorithm SHA256).Hash.ToLowerInvariant()
Set-Content -LiteralPath "$iso.sha256" -Value "$sha  $name" -Encoding ascii
$Context.OutputIso = $iso
$Context.OutputSha256 = $sha
$warning = if ($Context['HasUnattend']) { ' It contains your account password (Base64): keep it local.' } else { '' }
Write-GuildaLog -Component builder -Message "ISO ready: $iso (sha256 $sha). Test it in a VM first (spec 16.7).$warning"

@{ Status = 'Done'; Message = "$name ($sha)"; Data = @{ iso = $iso; sha256 = $sha } }
