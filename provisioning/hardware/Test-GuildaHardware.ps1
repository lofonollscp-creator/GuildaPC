# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
    Checks whether this PC can run Windows 11 and GuildaOS, and which profile suits it. Read-only.
.DESCRIPTION
    Reads the processor, memory, disks, UEFI firmware, Secure Boot (and its 2023 certificate), TPM,
    virtualization, the disk controller (Intel VMD/RST), network adapters, the firmware licence edition
    and BitLocker. It changes nothing. Run it in an elevated PowerShell 7 for the TPM, Secure Boot and
    BitLocker items; without elevation they show as unknown.

    Use it on the PC where GuildaOS will be installed, before building its ISO, and on the PC that will
    host a test VM (it suggests the VM's memory). Ok: fine. Info: worth knowing. Warn: it works with a
    cost, or needs a step first. Fail: it cannot be installed as is.
.EXAMPLE
    .\provisioning\hardware\Test-GuildaHardware.ps1
.EXAMPLE
    .\provisioning\hardware\Test-GuildaHardware.ps1 -OutFile D:\guilda-hardware.json
#>
#Requires -Version 7.4
[CmdletBinding()]
param(
    [ValidateSet('es', 'en')][string]$Language,
    # Also write the inventory, the checks and the recommendation as JSON to this file.
    [string]$OutFile,
    # Return the report object instead of printing it.
    [switch]$PassThru
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Guilda.Hardware.psm1') -Force
if (-not $Language) { $Language = Get-GuildaUiLanguage }

$inventory = Get-GuildaHardwareInventory
$report = [pscustomobject]@{
    inventory      = $inventory
    checks         = @(Get-GuildaHardwareCheck -Inventory $inventory -Language $Language)
    recommendation = Get-GuildaProfileRecommendation -Inventory $inventory
    language       = $Language
    checkedAt      = (Get-Date).ToUniversalTime().ToString('o')
}
if ($OutFile) {
    $dir = Split-Path -Parent ([IO.Path]::GetFullPath($OutFile))
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Path $dir -Force }
    $report | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $OutFile -Encoding utf8
}
if ($PassThru) { return $report }

$colour = @{ Ok = 'Green'; Info = 'Cyan'; Warn = 'Yellow'; Fail = 'Red' }
foreach ($c in $report.checks) {
    Write-Host ('{0,-5} ' -f $c.Status) -ForegroundColor $colour[$c.Status] -NoNewline
    Write-Host "$($c.Title): $($c.Detail)"
}
$r = $report.recommendation
$fails = @($report.checks | Where-Object Status -EQ 'Fail').Count
Write-Host ''
if ($Language -eq 'es') {
    if ($fails) { Write-Host "Hay $fails punto(s) en rojo: resuélvelos antes de instalar." -ForegroundColor Red }
    Write-Host "Perfil recomendado para este PC: $($r.Profile)$(if ($r.BelowFloor) { ' (está por debajo del mínimo de GuildaOS: 8 GB, 4 núcleos, 128 GB)' })"
    if ($r.VmMemoryGB) { Write-Host "Si este PC aloja la VM de pruebas: dale $($r.VmMemoryGB) GB de memoria y como mucho la mitad de los núcleos." }
    else { Write-Host 'Este PC tiene poca memoria para alojar una VM de pruebas.' }
} else {
    if ($fails) { Write-Host "$fails item(s) in red: solve them before installing." -ForegroundColor Red }
    Write-Host "Suggested profile for this PC: $($r.Profile)$(if ($r.BelowFloor) { ' (below the GuildaOS minimum: 8 GB, 4 cores, 128 GB)' })"
    if ($r.VmMemoryGB) { Write-Host "If this PC hosts the test VM: give it $($r.VmMemoryGB) GB of memory and at most half the cores." }
    else { Write-Host 'This PC has too little memory to host a test VM.' }
}
