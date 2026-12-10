# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
    Writes the winget packages of a GuildaOS profile as a WinGet Configuration file (DSC v3).
.DESCRIPTION
    For machines without GuildaOS: `winget configure -f <file>` installs the same packages. It does
    not apply registry policies, Office or WSL, and has no journal (ADR-0010). Use
    Invoke-GuildaProvision.ps1 for the full, undoable profile.
.EXAMPLE
    pwsh ./tools/software/Export-GuildaDscConfiguration.ps1 -ProfileName dev -Path ./dev.dsc.yaml
#>
#Requires -Version 7.4
[CmdletBinding(SupportsShouldProcess)]
param(
    [ValidatePattern('^[a-z0-9][a-z0-9-]{0,31}$')][string]$ProfileName = 'full',
    [Parameter(Mandatory)][string]$Path,
    [ValidatePattern('^(\*|[a-z0-9][a-z0-9.-]{1,79})$')][string[]]$IncludeOptional = @()
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repo = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
Import-Module (Join-Path $repo 'provisioning/modules/Guilda.Provision/Guilda.Provision.psm1') -Force
$definition = Get-GuildaProfile -Name $ProfileName -ProfilesRoot (Join-Path $repo 'provisioning/profiles')
$yaml = Export-GuildaWinGetConfiguration -Definition $definition -IncludeOptional $IncludeOptional
if ($PSCmdlet.ShouldProcess($Path, 'Write WinGet Configuration')) {
    Set-Content -LiteralPath $Path -Value $yaml -Encoding utf8 -NoNewline
    Write-Host "Written $Path"
}
