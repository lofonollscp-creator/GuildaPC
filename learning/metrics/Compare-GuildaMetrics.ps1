# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
    Compares two metrics snapshots and prints the deltas (spec section 16.5).
.EXAMPLE
    .\learning\metrics\Compare-GuildaMetrics.ps1 -Before results\20261210-100000-w0-clean.json -After results\20261212-090000-w1-base.json
#>
#Requires -Version 7.4
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Before,
    [Parameter(Mandatory)][string]$After,
    [switch]$AsMarkdown
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'GuildaMetrics.psm1') -Force

$rows = Compare-GuildaMetricSnapshot -Before $Before -After $After
if ($AsMarkdown) {
    '| Metric | Before | After | Delta | Delta % |'
    '|---|---:|---:|---:|---:|'
    foreach ($r in $rows) { "| $($r.Metric) | $($r.Before) | $($r.After) | $($r.Delta) | $($r.DeltaPercent) |" }
} else {
    $rows | Format-Table -AutoSize
}
