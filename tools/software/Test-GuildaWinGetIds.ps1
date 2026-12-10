# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
    Checks that every winget package id used by the GuildaOS profiles exists in its source.
.DESCRIPTION
    Read-only. Runs Find-WinGetPackage (Microsoft.WinGet.Client) for each WinGetPackage setting of
    the given profile (default: full, with every optional package) and prints the id, the latest
    version and the publisher. Exits with 1 if an id is missing. Run it in the test VM before
    applying a profile and record the result in docs/verification/.
.EXAMPLE
    pwsh ./tools/software/Test-GuildaWinGetIds.ps1
.EXAMPLE
    pwsh ./tools/software/Test-GuildaWinGetIds.ps1 -ProfileName dev -OutFile ids-dev.json
#>
#Requires -Version 7.4
[CmdletBinding()]
param(
    [ValidatePattern('^[a-z0-9][a-z0-9-]{0,31}$')][string]$ProfileName = 'full',
    [string]$OutFile
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repo = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
Import-Module (Join-Path $repo 'provisioning/modules/Guilda.Provision/Guilda.Provision.psm1') -Force
if (-not (Get-Module -ListAvailable -Name Microsoft.WinGet.Client)) {
    throw 'Install the Microsoft.WinGet.Client module first: Install-PSResource Microsoft.WinGet.Client'
}
Import-Module Microsoft.WinGet.Client

$definition = Get-GuildaProfile -Name $ProfileName -ProfilesRoot (Join-Path $repo 'provisioning/profiles')
$rows = foreach ($s in $definition.Settings | Where-Object Type -EQ 'WinGetPackage') {
    $source = if ($s['Source']) { $s.Source } else { 'winget' }
    $found = Find-WinGetPackage -Id $s.PackageId -MatchOption Equals -Source $source -ErrorAction SilentlyContinue |
        Where-Object { $_.Id -eq $s.PackageId } | Select-Object -First 1
    [pscustomobject]@{
        Setting  = $s.Id
        Id       = $s.PackageId
        Source   = $source
        Optional = [bool]$s['Optional']
        Found    = [bool]$found
        Version  = if ($found) { [string]$found.Version } else { $null }
        Name     = if ($found) { [string]$found.Name } else { $null }
    }
}
$rows | Format-Table -AutoSize | Out-String -Width 200 | Write-Host
if ($OutFile) { $rows | ConvertTo-Json | Set-Content -LiteralPath $OutFile -Encoding utf8 }
$missing = @($rows | Where-Object { -not $_.Found })
if ($missing) {
    Write-Host "Missing ids: $($missing.Id -join ', ')" -ForegroundColor Red
    exit 1
}
Write-Host "All $(@($rows).Count) ids found." -ForegroundColor Green
