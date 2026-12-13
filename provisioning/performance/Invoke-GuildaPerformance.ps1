# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
    GuildaOS performance tools in one command (ADR-0022): health report, startup apps, game session,
    frame-time benchmark and gaming advice. 'guilda health', 'guilda startup', 'guilda gamemode',
    'guilda bench' and 'guilda gaming' run this script.
.DESCRIPTION
    health              read-only report: boot time, startup apps, memory, disks, crashes, power, updates.
    startup list        the apps that start with Windows, on or off.
    startup disable X   turn app X off (as Settings > Apps > Startup does); enable X turns it on again.
    startup undo [-Id]  put back the last change (or the one with that id); 'startup changes' lists them.
    gamemode on|off|status
                        a game session: High performance power plan (if the PC has it), OneDrive paused,
                        and the apps listed in %LOCALAPPDATA%\GuildaOS\gamemode.json asked to close.
    bench -ProcessName game.exe [-Seconds 60] [-Label before]
                        records frame times with PresentMon and compares with the previous run.
    bench list          the saved measurements.
    gaming              read-only advice: drivers, memory channels, power, hybrid graphics, VBS.
    -Json prints JSON instead of text (used by the assistant and the CLI).
.EXAMPLE
    .\provisioning\performance\Invoke-GuildaPerformance.ps1 health
.EXAMPLE
    .\provisioning\performance\Invoke-GuildaPerformance.ps1 startup disable -Name Spotify
.EXAMPLE
    .\provisioning\performance\Invoke-GuildaPerformance.ps1 bench -ProcessName game.exe -Seconds 60 -Label before
#>
#Requires -Version 7.4
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '', Justification = 'The module functions it calls ask ShouldProcess; -WhatIf is passed to them.')]
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory, Position = 0)][ValidateSet('health', 'startup', 'gamemode', 'bench', 'gaming')][string]$Command,
    [Parameter(Position = 1)][ValidateSet('list', 'disable', 'enable', 'undo', 'changes', 'on', 'off', 'status', 'run')][string]$Action,
    [Parameter(Position = 2)][string]$Name,
    [ValidateSet('UserRun', 'MachineRun', 'MachineRun32', 'UserFolder', 'CommonFolder')][string]$Location,
    [ValidatePattern('^[0-9a-f]{8}$')][string]$Id,
    [string]$ProcessName,
    [ValidateRange(10, 600)][int]$Seconds = 60,
    [ValidatePattern('^[A-Za-z0-9._-]{1,40}$')][string]$Label = 'run',
    [ValidateSet('es', 'en')][string]$Language,
    [switch]$Json
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Guilda.Performance.psm1') -Force
if (-not $Language) { $Language = Get-GuildaPerformanceLanguage }
$es = $Language -eq 'es'
$colour = @{ Ok = 'Green'; Info = 'Cyan'; Warn = 'Yellow'; Fail = 'Red' }

function Write-Check([object[]]$Checks) {
    foreach ($c in $Checks) {
        Write-Host ('{0,-5} ' -f $c.Status) -ForegroundColor $colour[$c.Status] -NoNewline
        Write-Host "$($c.Title): $($c.Detail)"
    }
}
function Out-Result($Value) {
    if ($Json) { ConvertTo-Json -InputObject $Value -Depth 6 } else { $Value }
}

switch ($Command) {
    'health' {
        $checks = @(Get-GuildaHealthCheck -Inventory (Get-GuildaHealthInventory) -Language $Language)
        if ($Json) { return (Out-Result $checks) }
        Write-Check $checks
        Write-Host ''
        Write-Host $(if ($es) { 'Nada de esto ha cambiado el PC. Pregunta al asistente qué hacer con cada punto.' } else { 'None of this changed the PC. Ask the assistant what to do about each item.' })
    }
    'startup' {
        switch ($(if ($Action) { $Action } else { 'list' })) {
            'list' {
                $items = @(Get-GuildaStartupItem)
                if ($Json) { return (Out-Result $items) }
                foreach ($i in $items | Sort-Object Enabled, Name -Descending) {
                    $state = if ($i.Enabled) { if ($es) { 'activada  ' } else { 'on        ' } } else { if ($es) { 'desactivada' } else { 'off       ' } }
                    $tag = if ($i.Protected) { if ($es) { ' [Seguridad de Windows: no se toca]' } else { ' [Windows Security: never changed]' } } elseif ($i.Scope -eq 'Machine') { if ($es) { ' [todos los usuarios: requiere administrador]' } else { ' [all users: needs admin]' } } else { '' }
                    Write-Host "$state  $($i.Name)  ($($i.Location))$tag"
                }
            }
            { $_ -in 'disable', 'enable' } {
                if (-not $Name) { throw 'Give the app name: startup disable <name> (see startup list).' }
                $p = @{ Name = $Name; Enabled = ($_ -eq 'enable') }
                if ($Location) { $p.Location = $Location }
                $r = Set-GuildaStartupItem @p -WhatIf:$WhatIfPreference
                if ($Json -or -not $r) { return (Out-Result $r) }
                if (-not $r.Changed) { Write-Host $(if ($es) { "'$Name' ya estaba así." } else { "'$Name' was already like that." }) }
                elseif ($es) { Write-Host "Hecho. Para deshacerlo: guilda startup undo --id $($r.JournalId)" }
                else { Write-Host "Done. To undo it: guilda startup undo --id $($r.JournalId)" }
            }
            'undo' {
                $p = @{}; if ($Id) { $p.Id = $Id }
                $r = Undo-GuildaStartupChange @p -WhatIf:$WhatIfPreference
                if ($Json -or -not $r) { return (Out-Result $r) }
                Write-Host $(if ($es) { "'$($r.Name)' vuelve a estar como antes." } else { "'$($r.Name)' is back as it was." })
            }
            'changes' { Out-Result @(Get-GuildaStartupChange) }
            default { throw "startup takes list, disable, enable, undo or changes." }
        }
    }
    'gamemode' {
        switch ($(if ($Action) { $Action } else { 'status' })) {
            'on' {
                $r = Start-GuildaGameMode -WhatIf:$WhatIfPreference
                if ($Json -or -not $r) { return (Out-Result $r) }
                Write-Host $(if ($es) { 'Sesión de juego activada. Al terminar: guilda gamemode off' } else { 'Game session on. When you finish: guilda gamemode off' })
                if ($r.PSObject.Properties['Notes'] -and 'no-high-performance-scheme' -in $r.Notes) {
                    Write-Host $(if ($es) { 'Este PC no tiene el plan "Alto rendimiento": pon el modo de energía en "Máximo rendimiento" (ms-settings:powersleep).' } else { 'This PC has no "High performance" plan: set the power mode to "Best performance" (ms-settings:powersleep).' })
                }
            }
            'off' {
                $r = Stop-GuildaGameMode -WhatIf:$WhatIfPreference
                if ($Json -or -not $r) { return (Out-Result $r) }
                Write-Host $(if ($es) { 'Sesión de juego terminada; el PC vuelve a estar como antes.' } else { 'Game session ended; the PC is back as it was.' })
            }
            'status' { Out-Result (Get-GuildaGameModeStatus) }
            default { throw 'gamemode takes on, off or status.' }
        }
    }
    'bench' {
        if ($Action -eq 'list') { return (Out-Result @(Get-GuildaBenchResult -ProcessName $ProcessName)) }
        if (-not $ProcessName) { throw 'Give the game''s process name: bench -ProcessName game.exe (Task Manager > Details shows it).' }
        $r = Measure-GuildaGamePerformance -ProcessName $ProcessName -Seconds $Seconds -Label $Label -WhatIf:$WhatIfPreference
        if ($Json -or -not $r) { return (Out-Result $r) }
        if ($es) { Write-Host "$($r.Game) [$($r.Label)]: $($r.AvgFps) FPS de media, 1 % bajo $($r.Low1Fps) FPS, $($r.Frames) fotogramas." }
        else { Write-Host "$($r.Game) [$($r.Label)]: $($r.AvgFps) FPS average, 1 % low $($r.Low1Fps) FPS, $($r.Frames) frames." }
        if ($r.PSObject.Properties['Change']) {
            $c = $r.Change
            if ($es) { Write-Host "Frente a '$($r.PreviousLabel)': media $($c.AvgFps) %, 1 % bajo $($c.Low1Fps) %.$(if ($c.Noise) { ' Menos del 3 %: puede ser ruido, repite la medida.' })" }
            else { Write-Host "Against '$($r.PreviousLabel)': average $($c.AvgFps) %, 1 % low $($c.Low1Fps) %.$(if ($c.Noise) { ' Under 3 %: it may be noise, measure again.' })" }
        }
    }
    'gaming' {
        $advice = @(Get-GuildaGamingAdvice -Inventory (Get-GuildaGamingInventory) -Language $Language)
        if ($Json) { return (Out-Result $advice) }
        Write-Check $advice
    }
}
