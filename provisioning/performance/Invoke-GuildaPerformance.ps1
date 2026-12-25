# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
    GuildaOS performance tools in one command (ADR-0022, ADR-0023): health report, startup apps, game session,
    frame-time benchmark and gaming advice; security audit, backup, app updates, weekly check, reports, network, local AI. 'guilda health', 'guilda startup', 'guilda gamemode',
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
    security            read-only audit: antivirus, firewall, BitLocker, Secure Boot, TPM, VBS, UAC, accounts.
    backup set|run|restore|status
                        copies your folders to a drive or network folder (never deletes there), checks
                        the copy, restores without overwriting.
    apps list|update|hold|release|setup
                        winget app updates with a preview; held apps are never updated.
    check [-Notify]     every read-only report; with -Notify, a notification if something needs a look.
    schedule on|off|status
                        the weekly check (Mondays 10:00, as you, not elevated).
    report [-OutDirectory]  this PC's report as JSON; fleet <folder> makes one HTML page of many.
    net ping|dns        latency, jitter and loss; encrypted DNS (-Provider cloudflare|quad9|google|reset).
    ai                  which local Ollama models fit this PC.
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
    [Parameter(Mandatory, Position = 0)][ValidateSet('health', 'startup', 'gamemode', 'bench', 'gaming', 'security', 'backup', 'apps', 'check', 'schedule', 'report', 'fleet', 'net', 'ai')][string]$Command,
    [Parameter(Position = 1)][ValidateSet('list', 'disable', 'enable', 'undo', 'changes', 'on', 'off', 'status', 'run', 'set', 'restore', 'update', 'hold', 'release', 'setup', 'ping', 'dns', 'suggest')][string]$Action,
    [Parameter(Position = 2)][string]$Name,
    [ValidateSet('UserRun', 'MachineRun', 'MachineRun32', 'UserFolder', 'CommonFolder')][string]$Location,
    [ValidatePattern('^[0-9a-f]{8}$')][string]$Id,
    [string]$ProcessName,
    [ValidateRange(10, 600)][int]$Seconds = 60,
    [ValidatePattern('^[A-Za-z0-9._-]{1,40}$')][string]$Label = 'run',
    [string]$Destination,
    [string[]]$Folders,
    [string]$To,
    [switch]$All,
    [ValidateSet('cloudflare', 'quad9', 'google', 'reset', 'status')][string]$Provider = 'status',
    [string[]]$Target,
    [ValidateRange(4, 100)][int]$Count = 20,
    [string]$OutDirectory,
    [string]$OutFile,
    [switch]$Notify,
    [ValidateSet('es', 'en')][string]$Language,
    [switch]$Json
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Guilda.Performance.psm1') -Force
foreach ($m in 'Guilda.Security', 'Guilda.Backup', 'Guilda.Apps', 'Guilda.Fleet', 'Guilda.Network', 'Guilda.LocalAI') {
    Import-Module (Join-Path $PSScriptRoot "$m.psm1") -Force
}
if (-not $Language) { $Language = Get-GuildaPerformanceLanguage }
# 'pwsh -File' passes "a,b" as one string: lists from the guilda CLI arrive comma-separated.
if ($Target) { $Target = @($Target | ForEach-Object { $_ -split ',' } | Where-Object { $_ }) }
if ($Folders) { $Folders = @($Folders | ForEach-Object { $_ -split ',' } | Where-Object { $_ }) }
$es = $Language -eq 'es'
$colour = @{ Ok = 'Green'; Info = 'Cyan'; Warn = 'Yellow'; Fail = 'Red' }

function Write-Check([object[]]$Checks) {
    foreach ($c in $Checks) {
        Write-Host ('{0,-5} ' -f $c.Status) -ForegroundColor $colour[$c.Status] -NoNewline
        Write-Host "$($c.Title): $($c.Detail)"
        if ($c.PSObject.Properties['Command'] -and $c.Command -and $c.Status -ne 'Ok') { Write-Host "      > $($c.Command)" -ForegroundColor DarkGray }
    }
}
function Get-SafeAppUpdateCount {
    try { if (Test-GuildaWinGetModule) { @(Get-GuildaAppUpdate | Where-Object { -not $_.Held }).Count } else { $null } } catch { $null }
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
    'security' {
        $checks = @(Get-GuildaSecurityCheck -Inventory (Get-GuildaSecurityInventory) -Language $Language)
        if ($Json) { return (Out-Result $checks) }
        Write-Check $checks
        Write-Host ''
        Write-Host $(if ($es) { 'Solo lectura: nada de esto ha cambiado el PC. Como administrador se ven BitLocker, el arranque seguro y el TPM.' } else { 'Read-only: none of this changed the PC. BitLocker, Secure Boot and the TPM are visible when elevated.' })
    }
    'backup' {
        switch ($(if ($Action) { $Action } else { 'status' })) {
            'set' {
                $dest = if ($Destination) { $Destination } elseif ($Name) { $Name } else { throw 'Give the destination: backup set E:\ (or a network folder).' }
                $p = @{ Destination = $dest }; if ($Folders) { $p.Folders = $Folders }
                Out-Result (Set-GuildaBackupConfig @p -WhatIf:$WhatIfPreference)
            }
            'run' {
                $r = Invoke-GuildaBackup -WhatIf:$WhatIfPreference
                if ($Json -or -not $r) { return (Out-Result $r) }
                foreach ($f in $r.Folders) { Write-Host ('{0,-10} {1}  ->  {2}' -f $f.Status, $f.Source, $f.Target) -ForegroundColor $(if ($f.Status -in 'Verified', 'Copied') { 'Green' } elseif ($f.Status -eq 'Missing') { 'DarkGray' } else { 'Yellow' }) }
                Write-Host $(if ($r.Ok) { if ($es) { 'Copia terminada. Nada se ha borrado en el destino.' } else { 'Backup finished. Nothing was deleted at the destination.' } } else { if ($es) { "Algo ha fallado: mira el registro $($r.Log)" } else { "Something failed: see the log $($r.Log)" } })
            }
            'restore' {
                $folder = if ($Name) { $Name } else { throw 'Which folder? backup restore Documents' }
                $p = @{ Folder = $folder }; if ($To) { $p.To = $To }
                $r = Restore-GuildaBackup @p -WhatIf:$WhatIfPreference
                if ($Json -or -not $r) { return (Out-Result $r) }
                Write-Host $(if ($es) { "Restaurado en $($r.To). Ningún archivo se ha sobrescrito." } else { "Restored into $($r.To). No file was overwritten." })
            }
            'status' { Out-Result (Get-GuildaBackupStatus) }
            default { throw 'backup takes set, run, restore or status.' }
        }
    }
    'apps' {
        switch ($(if ($Action) { $Action } else { 'list' })) {
            'list' {
                $u = Get-GuildaAppUpdate
                if ($Json) { return (Out-Result $u) }
                if (-not $u.Count) { Write-Host $(if ($es) { 'Todas las apps de winget están al día.' } else { 'Every winget app is up to date.' }); return }
                foreach ($a in $u) { Write-Host ('{0,-40} {1} -> {2}{3}' -f $a.Name, $a.Installed, $a.Available, $(if ($a.Held) { if ($es) { '  [retenida]' } else { '  [held]' } })) }
                Write-Host $(if ($es) { 'Para actualizar: guilda apps update --all (o una: guilda apps update <id>).' } else { 'To update: guilda apps update --all (or one: guilda apps update <id>).' })
            }
            'update' {
                $p = @{}; if ($All) { $p.All = $true } elseif ($Name) { $p.Id = @($Name) } else { throw 'apps update <id> or apps update -All.' }
                $r = Update-GuildaApp @p -WhatIf:$WhatIfPreference
                if ($Json) { return (Out-Result $r) }
                foreach ($a in $r) { Write-Host ('{0,-6} {1} {2} -> {3}' -f $(if ($a.Ok) { 'Ok' } else { 'Error' }), $a.Name, $a.From, $a.To) -ForegroundColor $(if ($a.Ok) { 'Green' } else { 'Yellow' }) }
            }
            { $_ -in 'hold', 'release' } {
                if (-not $Name) { throw "apps $_ <id>" }
                Out-Result (Set-GuildaAppHold -Id $Name -Held ($_ -eq 'hold') -WhatIf:$WhatIfPreference)
            }
            'setup' { Install-GuildaWinGetModule -WhatIf:$WhatIfPreference }
            default { throw 'apps takes list, update, hold, release or setup.' }
        }
    }
    'check' {
        # The weekly check: every read-only report, a notification only if something needs a look.
        $health = @(try { Get-GuildaHealthCheck -Inventory (Get-GuildaHealthInventory) -Language $Language } catch { @() })
        $security = @(try { Get-GuildaSecurityCheck -Inventory (Get-GuildaSecurityInventory) -Language $Language } catch { @() })
        $updates = Get-SafeAppUpdateCount
        $summary = Get-GuildaWeeklyCheckSummary -Health $health -Security $security -AppUpdates ([int]($updates ?? 0)) -Language $Language
        Write-GuildaJsonFile -Path (Join-Path (Get-GuildaPerformanceDataRoot) 'weekly-check.json') -Value @{ At = (Get-Date).ToUniversalTime().ToString('o'); Items = $summary.Items }
        if ($Notify -and $summary.Notify) { Show-GuildaNotification -Title $summary.Title -Body $summary.Body }
        Out-Result $summary
    }
    'schedule' {
        switch ($(if ($Action) { $Action } else { 'status' })) {
            'on' { Enable-GuildaWeeklyCheck -ScriptPath $PSCommandPath -WhatIf:$WhatIfPreference; if (-not $Json) { Write-Host $(if ($es) { 'Comprobación semanal activada: los lunes a las 10:00 (o al encender). Solo avisa; no cambia nada.' } else { 'Weekly check on: Mondays at 10:00 (or at the next start). It only notifies; it changes nothing.' }) } }
            'off' { Disable-GuildaWeeklyCheck -WhatIf:$WhatIfPreference }
            'status' { Out-Result (Get-GuildaWeeklyCheckStatus) }
            default { throw 'schedule takes on, off or status.' }
        }
    }
    'report' {
        $p = @{
            Health     = @(try { Get-GuildaHealthCheck -Inventory (Get-GuildaHealthInventory) -Language $Language } catch { @() })
            Security   = @(try { Get-GuildaSecurityCheck -Inventory (Get-GuildaSecurityInventory) -Language $Language } catch { @() })
            Backup     = (Get-GuildaBackupSummary)
            AppUpdates = (Get-SafeAppUpdateCount)
            Language   = $Language
        }
        if ($OutDirectory) { $p.OutDirectory = $OutDirectory }
        $r = New-GuildaPcReport @p -WhatIf:$WhatIfPreference
        if ($Json -or -not $r) { return (Out-Result $(if ($r) { $r.Path })) }
        Write-Host $(if ($es) { "Informe guardado en $($r.Path)" } else { "Report saved to $($r.Path)" })
    }
    'fleet' {
        $folder = if ($OutDirectory) { $OutDirectory } elseif ($Name) { $Name } else { throw 'Give the folder with the reports: fleet \\server\reports' }
        $p = @{ Folder = $folder; Language = $Language }; if ($OutFile) { $p.OutFile = $OutFile }
        $r = New-GuildaFleetReport @p -WhatIf:$WhatIfPreference
        if ($Json -or -not $r) { return (Out-Result $r) }
        Write-Host $(if ($es) { "Página con $($r.Pcs) PC(s): $($r.Path)" } else { "Page with $($r.Pcs) PC(s): $($r.Path)" })
        if ($r.Skipped.Count) { Write-Host (($r.Skipped) -join "`n") -ForegroundColor Yellow }
    }
    'net' {
        switch ($(if ($Action) { $Action } else { 'ping' })) {
            'ping' {
                $p = @{ Count = $Count }; if ($Target) { $p.Target = $Target } elseif ($Name) { $p.Target = @($Name) }
                $r = Measure-GuildaNetwork @p
                if ($Json) { return (Out-Result $r) }
                Write-Host $(if ($es) { "Conexión: $($r.Connection ?? '?')" } else { "Connection: $($r.Connection ?? '?')" })
                foreach ($x in $r.Results) {
                    Write-Host ('{0,-5} ' -f $x.Status) -ForegroundColor $colour[$x.Status] -NoNewline
                    Write-Host ('{0,-28} {1} ms ({2}-{3}), jitter {4} ms, {5} % {6}' -f $x.Target, $x.AvgMs, $x.MinMs, $x.MaxMs, $x.JitterMs, $x.LossPct, $(if ($es) { 'perdidos' } else { 'lost' }))
                }
                if ($r.Connection -eq 'WiFi') { Write-Host $(if ($es) { 'Vas por Wi-Fi: para jugar o en videollamadas, un cable da menos latencia y menos jitter.' } else { 'You are on Wi-Fi: for games and video calls, a cable gives lower latency and jitter.' }) }
            }
            'dns' {
                switch ($Provider) {
                    'status' { Out-Result (Get-GuildaEncryptedDnsStatus) }
                    'reset' { Out-Result (Reset-GuildaEncryptedDns -WhatIf:$WhatIfPreference) }
                    default { Out-Result (Set-GuildaEncryptedDns -Provider $Provider -WhatIf:$WhatIfPreference) }
                }
            }
            default { throw 'net takes ping or dns.' }
        }
    }
    'ai' {
        $hw = Get-GuildaAiHardware
        $advice = Get-GuildaAiModelAdvice -VramGB $hw.VramGB -RamGB ([double]($hw.RamGB ?? 0)) -Language $Language
        if ($Json) { return (Out-Result ([ordered]@{ Hardware = $hw; Advice = $advice })) }
        Write-Host $advice.Summary
        foreach ($m in $advice.Models) { Write-Host ('  {0,-14} {1,-5} ~{2} GB  {3}' -f $m.Model, $m.Params, $m.NeedGB, $m.Note) }
        if ($advice.Next.Count) { Write-Host ''; $advice.Next | ForEach-Object { Write-Host "  > $_" -ForegroundColor DarkGray } }
    }
}
