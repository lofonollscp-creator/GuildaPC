# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
    Captures a metrics snapshot of this Windows system and saves it as JSON (spec section 16.5).
.DESCRIPTION
    Run inside the test VM (or PC), preferably elevated so that Appx provisioned packages and boot
    performance events can be read. Results go to learning/metrics/results/<timestamp>-<label>.json
    by default. Compare two snapshots with Compare-GuildaMetrics.ps1.
.EXAMPLE
    .\learning\metrics\Get-GuildaSystemMetrics.ps1 -Label w0-clean -SettleSeconds 300
#>
#Requires -Version 7.4
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[a-z0-9][a-z0-9._-]{0,63}$')][string]$Label,
    [ValidateRange(0, 3600)][int]$SettleSeconds = 0,
    [string]$OutputDirectory = (Join-Path $PSScriptRoot 'results')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'GuildaMetrics.psm1') -Force

if (-not $IsWindows) { throw 'Metrics are collected on Windows (run this inside the test VM or the PC).' }

$snapshot = Get-GuildaMetricSnapshot -Label $Label -SettleSeconds $SettleSeconds
if (-not (Test-Path -LiteralPath $OutputDirectory)) { $null = New-Item -ItemType Directory -Path $OutputDirectory -Force }
$file = Join-Path $OutputDirectory ("{0}-{1}.json" -f (Get-Date -Format 'yyyyMMdd-HHmmss'), $Label)
$snapshot | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $file -Encoding utf8

foreach ($n in $snapshot.notes) { Write-Warning $n }
Write-Information "Saved $file" -InformationAction Continue
$snapshot
