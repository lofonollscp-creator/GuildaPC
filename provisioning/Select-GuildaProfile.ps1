# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
    Asks which GuildaOS profile to apply on this PC, suggests one from its hardware, and applies it.
.DESCRIPTION
    The final ISO runs it at the first sign-in (ADR-0021, amended 2026-12-11):
      -Register   in the elevated first-logon steps: it checks the hardware (read-only), saves the
                  report to %ProgramData%\GuildaOS\logs\hardware.json and opens the menu where it can be
                  seen: now, if the desktop is already up, or else through the signed-in user's RunOnce key.
      (no switch) the menu: it shows the hardware warnings, the profiles and the suggested one (Enter
                  takes it), then applies the choice with Invoke-GuildaProvision.ps1, elevated (UAC).
    It can be run again at any time; choosing 0 applies nothing.
.EXAMPLE
    pwsh -File "$env:ProgramData\GuildaOS\layer\provisioning\Select-GuildaProfile.ps1"
.EXAMPLE
    .\provisioning\Select-GuildaProfile.ps1 -ProfileName standard -WhatIf
#>
#Requires -Version 7.4
[CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'Menu')]
param(
    [Parameter(ParameterSetName = 'Register', Mandatory)][switch]$Register,
    # Apply this profile without the menu.
    [Parameter(ParameterSetName = 'Menu')][ValidateSet('base', 'lite', 'standard', 'full', 'business', 'gaming')][string]$ProfileName,
    [ValidateSet('es', 'en')][string]$Language,
    [string]$ReportPath = (Join-Path ($env:ProgramData ?? [IO.Path]::GetTempPath()) 'GuildaOS\logs\hardware.json')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'hardware/Guilda.Hardware.psm1') -Force
if (-not $Language) { $Language = Get-GuildaUiLanguage }
$es = $Language -eq 'es'
$provision = Join-Path $PSScriptRoot 'Invoke-GuildaProvision.ps1'

if ($Register) {
    # Elevated, at the first sign-in: the TPM and Secure Boot can only be read elevated.
    $inventory = Get-GuildaHardwareInventory
    $report = [pscustomobject]@{
        inventory = $inventory; checks = @(Get-GuildaHardwareCheck -Inventory $inventory -Language $Language)
        recommendation = Get-GuildaProfileRecommendation -Inventory $inventory; language = $Language
        checkedAt = (Get-Date).ToUniversalTime().ToString('o')
    }
    $command = "`"$(Join-Path $PSHOME 'pwsh.exe')`" -NoProfile -File `"$PSCommandPath`""
    if ($PSCmdlet.ShouldProcess('HKCU RunOnce GuildaOSProfile', "Write $ReportPath and open the profile menu at the desktop")) {
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $ReportPath) -Force
        $report | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $ReportPath -Encoding utf8
        $session = (Get-Process -Id $PID).SessionId
        if (Get-Process -Name explorer -ErrorAction SilentlyContinue | Where-Object SessionId -EQ $session) {
            # The desktop is already up (the first-logon steps may finish after it): open the menu now.
            Start-Process -FilePath (Join-Path $PSHOME 'pwsh.exe') -ArgumentList "-NoProfile -File `"$PSCommandPath`""
            Write-Host "Hardware: $($report.recommendation.Profile) suggested; the profile menu is open on the desktop."
        } else {
            $key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce'
            if (-not (Test-Path $key)) { $null = New-Item -Path $key -Force }
            Set-ItemProperty -Path $key -Name 'GuildaOSProfile' -Value $command
            Write-Host "Hardware: $($report.recommendation.Profile) suggested; the profile menu opens at the desktop."
        }
    }
    return
}

# The menu. The report from the first sign-in is used when present (it was read elevated).
$report = $null
if (Test-Path -LiteralPath $ReportPath) { try { $report = Get-Content -Raw -LiteralPath $ReportPath | ConvertFrom-Json -AsHashtable } catch { $report = $null } }
if ($report) {
    $inventory = $report['inventory']
} else {
    $inventory = Get-GuildaHardwareInventory
}
$checks = @(Get-GuildaHardwareCheck -Inventory $inventory -Language $Language)
$recommended = (Get-GuildaProfileRecommendation -Inventory $inventory).Profile
$options = @(Get-GuildaProfileOption -Language $Language)

$choice = $ProfileName
if (-not $choice) {
    Write-Host ''
    Write-Host $(if ($es) { 'GuildaOS: elige qué instalar en este PC' } else { 'GuildaOS: choose what to install on this PC' }) -ForegroundColor Cyan
    $notes = @($checks | Where-Object { $_.Status -in 'Warn', 'Fail' })
    if ($notes.Count) {
        Write-Host ''
        foreach ($c in $notes) { Write-Host "[$($c.Status)] $($c.Title): $($c.Detail)" -ForegroundColor $(if ($c.Status -eq 'Fail') { 'Red' } else { 'Yellow' }) }
    }
    $mem = $inventory['MemoryGB']
    Write-Host ''
    if ($null -ne $mem) { Write-Host $(if ($es) { "Memoria: $mem GB." } else { "Memory: $mem GB." }) }
    foreach ($o in $options) {
        $mark = if ($o.Profile -eq $recommended) { $(if ($es) { '  <- recomendado' } else { '  <- suggested' }) } else { '' }
        Write-Host ("  {0}) {1}{2}" -f $o.Key, $o.Text, $mark)
    }
    while ($true) {
        $answer = Read-Host $(if ($es) { "Número (Enter = $recommended)" } else { "Number (Enter = $recommended)" })
        $choice = Resolve-GuildaProfileChoice -Answer $answer -Option $options -Default $recommended
        if ($choice) { break }
        Write-Host $(if ($es) { 'Esa opción no existe.' } else { 'That is not an option.' }) -ForegroundColor Yellow
    }
}

$again = "pwsh -File `"$PSCommandPath`""
if ($choice -eq 'none') {
    Write-Host $(if ($es) { "No se aplica ningún perfil. Para elegirlo más tarde: $again" } else { "No profile applied. To choose later: $again" })
    return
}
$minimum = ($options | Where-Object Profile -EQ $choice).MinMemoryGB
if ($null -ne $inventory['MemoryGB'] -and $inventory['MemoryGB'] -lt 0.9 * $minimum) {
    Write-Warning $(if ($es) { "'$choice' va mejor con $minimum GB o más: funcionará, pero lento." } else { "'$choice' is best with $minimum GB or more: it works, but slowly." })
}

if (-not $PSCmdlet.ShouldProcess($choice, 'Apply the GuildaOS profile (elevated)')) { return }
$isAdmin = $IsWindows -and ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if ($isAdmin) {
    & $provision -Profile $choice
} else {
    # The menu runs as the signed-in user; applying a profile needs an administrator (UAC asks).
    $done = if ($es) { 'Listo. Pulsa Enter para cerrar' } else { 'Done. Press Enter to close' }
    $inner = "& '$($provision.Replace("'", "''"))' -Profile $choice; Read-Host '$done'"
    $p = Start-Process -FilePath (Join-Path $PSHOME 'pwsh.exe') -ArgumentList "-NoProfile -Command `"$inner`"" -Verb RunAs -Wait -PassThru
    if ($p.ExitCode) { Write-Warning $(if ($es) { "El perfil terminó con errores (código $($p.ExitCode)). Puedes repetirlo: $again" } else { "The profile ended with errors (code $($p.ExitCode)). You can run it again: $again" }) }
}
