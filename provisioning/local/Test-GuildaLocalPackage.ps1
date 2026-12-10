# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
    Checks a local package folder (W9, ADR-0018) and prints the report; never runs the package's code.
.DESCRIPTION
    Used by people and by guilda-core's self tools (with -Json). The exit code is 0 when the package is
    valid and 1 when it is not, so callers do not have to parse the text.
.EXAMPLE
    .\provisioning\local\Test-GuildaLocalPackage.ps1 -Path $HOME\guildaos-local\packages\Guilda.Local.MyTools
.EXAMPLE
    .\provisioning\local\Test-GuildaLocalPackage.ps1 -Path .\Guilda.Local.MyTools -Json -Analyzer IfAvailable
#>
#Requires -Version 7.4
[CmdletBinding()]
param(
    [Parameter(Mandatory, Position = 0)][string]$Path,
    [ValidateSet('Require', 'IfAvailable', 'Skip')][string]$Analyzer = 'Require',
    [switch]$Json
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'Guilda.LocalPackage.psm1') -Force
$report = Test-GuildaLocalPackage -Path $Path -Analyzer $Analyzer

if ($Json) {
    $report | ConvertTo-Json -Depth 5 -Compress
} else {
    $state = if ($report.Ok) { 'valid' } else { 'NOT valid' }
    Write-Host "$($report.Name) $($report.Version): $state ($(@($report.Files).Count) files)"
    foreach ($p in $report.Problems) { Write-Host " - $p" }
}
exit ([int](-not $report.Ok))
