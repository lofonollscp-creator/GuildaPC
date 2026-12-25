# SPDX-License-Identifier: GPL-3.0-or-later
# GuildaOS performance tools (W11, ADR-0022): a read-only health report, startup apps you can turn off and
# back on, a game session that changes a few things and restores them, a frame-time benchmark with
# PresentMon, and gaming advice from the hardware.
#
# What this module never does (CLAUDE.md, spec 3.5): stop or disable services, touch Defender, the
# firewall, Windows Update, VBS/HVCI, Secure Boot or the boot configuration, or kill processes. Every
# change it makes is written to a journal under %LOCALAPPDATA%\GuildaOS first, so it can be undone.

#Requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# =================================================================================================
# Text
# =================================================================================================

$script:Text = @{
    es = @{
        boot = 'Arranque'; bootDegrade = 'Lo que frena el arranque'; startup = 'Apps de inicio'; memory = 'Memoria'
        commit = 'Memoria comprometida'; disk = 'Disco {0}'; uptime = 'Tiempo encendido'; reboot = 'Reinicio pendiente'
        stability = 'Estabilidad'; crashes = 'Programas que fallan'; power = 'Energía'; updates = 'Actualizaciones'
        topProcesses = 'Lo que más memoria usa'
        bootTime = 'El último arranque tardó {0} s (Windows mide hasta que el escritorio responde).'
        bootSlow = 'Es lento. Lo más eficaz es quitar apps de inicio: guilda startup list.'
        bootNone = 'Windows no ha registrado ningún arranque todavía (o hace falta PowerShell como administrador para leerlo).'
        degraders = 'Windows anotó que estos retrasaron el arranque: {0}.'
        startupCount = '{0} app(s) arrancan con Windows: {1}.'
        startupMany = 'Son muchas: cada una gasta memoria y retrasa el escritorio. Desactiva las que no uses: guilda startup disable <nombre>.'
        memFree = '{0} GB libres de {1} GB ({2} %).'
        memLow = 'Queda poca memoria libre: cierra programas o revisa las apps de inicio.'
        commitUse = '{0} % del límite (memoria más archivo de paginación).'
        commitHigh = 'Cerca del límite: Windows empezará a ir lento o a cerrar programas.'
        diskFree = '{0} GB libres de {1} GB ({2} %).'
        diskLow = 'Poco espacio libre: activa el Sensor de almacenamiento (ms-settings:storagepolicies) o mira qué ocupa con WinDirStat.'
        uptimeDays = 'Encendido desde hace {0} día(s) sin reiniciar.'
        uptimeLong = 'Reinicia de vez en cuando: aplica actualizaciones y libera memoria.'
        rebootYes = 'Windows espera un reinicio para terminar de instalar actualizaciones.'
        rebootNo = 'No hay reinicios pendientes.'
        stabilityIndex = 'Índice de estabilidad de Windows: {0} de 10.'
        stabilityLow = 'Ha habido fallos: mira el Monitor de confiabilidad (perfmon /rel).'
        crashList = 'Fallos en los últimos 30 días: {0}.'
        crashNone = 'Ningún programa ha fallado en los últimos 30 días.'
        onAc = 'Con el cargador conectado. Plan de energía: {0}.'
        onBattery = 'Con batería. Plan de energía: {0}.'
        noBattery = 'Equipo de sobremesa. Plan de energía: {0}.'
        powerAdvice = 'Con el cargador, pon el modo de energía en "Máximo rendimiento"; con batería, en "Equilibrado" (ms-settings:powersleep). Windows recuerda cada uno por separado.'
        updateDays = 'La última actualización se instaló hace {0} día(s).'
        updateOld = 'Hace mucho: abre Windows Update (ms-settings:windowsupdate).'
        processList = '{0}.'
        unknown = 'No se pudo leer.'
        backup = 'Copia de seguridad'
        backupNone = 'No hay copia de seguridad configurada. Con un disco externo o una carpeta de red: guilda backup set E:\ y luego guilda backup run.'
        backupDays = 'La última copia correcta es de hace {0} día(s).'
        backupOld = 'Hace más de una semana: guilda backup run.'
        backupNever = 'Hay destino configurado pero ninguna copia correcta todavía: guilda backup run.'
        gpu = 'Gráfica'; gpuDriver = 'Controlador de la gráfica'; memoryChannels = 'Canales de memoria'; powerSource = 'Alimentación'
        hybrid = 'Gráfica para cada juego'; vbs = 'Integridad de memoria (VBS/HVCI)'; vendorApp = 'App del fabricante'; gameMode = 'Modo de juego de Windows'
        gpuList = '{0}.'
        driverAge = '{0}: versión {1}, del {2} (hace {3} días).'
        driverOld = 'Tiene más de 6 meses: actualízalo con la app de tu fabricante (mejora el rendimiento y corrige fallos en juegos nuevos).'
        oneModule = 'Hay un solo módulo de memoria ({0} GB): suele funcionar en un canal, y la gráfica integrada rinde bastante menos. Con dos módulos iguales irá en doble canal.'
        twoModules = '{0} módulos: lo normal es que funcionen en doble canal.'
        soldered = 'La memoria parece soldada a la placa ({0}); el fabricante decide los canales y no se puede cambiar.'
        onAcGame = 'Con el cargador conectado: bien para jugar.'
        onBatteryGame = 'Con batería: el portátil limita la potencia. Conecta el cargador para jugar.'
        hybridAdvice = 'Hay dos gráficas. Elige "Alto rendimiento" para cada juego en Configuración > Pantalla > Gráficos (ms-settings:display-advancedgraphics).'
        vbsOnGame = 'Activada. Protege el núcleo de Windows y cuesta algo de rendimiento en algunos juegos. GuildaOS nunca la desactiva; si decides hacerlo tú, es en Seguridad de Windows > Seguridad del dispositivo > Aislamiento del núcleo, y bajas la protección del PC.'
        vbsOffGame = 'Desactivada.'
        vendorAdvice = 'Instala la app de {0} para los controladores: {1}.'
        vendorManual = 'Descarga la app de {0} desde su web oficial ({1}): no está en winget.'
        gameModeAdvice = 'Viene activado en Windows 11. Compruébalo en ms-settings:gaming-gamemode.'
    }
    en = @{
        boot = 'Boot'; bootDegrade = 'What slows the boot'; startup = 'Startup apps'; memory = 'Memory'
        commit = 'Committed memory'; disk = 'Disk {0}'; uptime = 'Uptime'; reboot = 'Pending restart'
        stability = 'Stability'; crashes = 'Programs that crash'; power = 'Power'; updates = 'Updates'
        topProcesses = 'Using the most memory'
        bootTime = 'The last boot took {0} s (Windows measures until the desktop responds).'
        bootSlow = 'That is slow. Turning off startup apps helps most: guilda startup list.'
        bootNone = 'Windows has not recorded a boot yet (or it needs an elevated PowerShell to read it).'
        degraders = 'Windows noted that these delayed the boot: {0}.'
        startupCount = '{0} app(s) start with Windows: {1}.'
        startupMany = 'That is a lot: each one uses memory and delays the desktop. Turn off the ones you do not use: guilda startup disable <name>.'
        memFree = '{0} GB free of {1} GB ({2} %).'
        memLow = 'Little free memory: close programs or review the startup apps.'
        commitUse = '{0} % of the limit (memory plus page file).'
        commitHigh = 'Near the limit: Windows will slow down or close programs.'
        diskFree = '{0} GB free of {1} GB ({2} %).'
        diskLow = 'Little free space: turn on Storage Sense (ms-settings:storagepolicies) or see what uses it with WinDirStat.'
        uptimeDays = 'On for {0} day(s) without a restart.'
        uptimeLong = 'Restart now and then: it applies updates and frees memory.'
        rebootYes = 'Windows is waiting for a restart to finish installing updates.'
        rebootNo = 'No pending restart.'
        stabilityIndex = 'Windows stability index: {0} out of 10.'
        stabilityLow = 'There were failures: see Reliability Monitor (perfmon /rel).'
        crashList = 'Crashes in the last 30 days: {0}.'
        crashNone = 'No program crashed in the last 30 days.'
        onAc = 'On the charger. Power plan: {0}.'
        onBattery = 'On battery. Power plan: {0}.'
        noBattery = 'Desktop PC. Power plan: {0}.'
        powerAdvice = 'On the charger, set the power mode to "Best performance"; on battery, "Balanced" (ms-settings:powersleep). Windows remembers each one separately.'
        updateDays = 'The last update was installed {0} day(s) ago.'
        updateOld = 'That is long ago: open Windows Update (ms-settings:windowsupdate).'
        processList = '{0}.'
        unknown = 'Could not be read.'
        backup = 'Backup'
        backupNone = 'No backup is set up. With an external drive or a network folder: guilda backup set E:\ then guilda backup run.'
        backupDays = 'The last good backup is {0} day(s) old.'
        backupOld = 'More than a week: guilda backup run.'
        backupNever = 'A destination is set but there is no good backup yet: guilda backup run.'
        gpu = 'Graphics'; gpuDriver = 'Graphics driver'; memoryChannels = 'Memory channels'; powerSource = 'Power source'
        hybrid = 'Graphics for each game'; vbs = 'Memory integrity (VBS/HVCI)'; vendorApp = 'Vendor app'; gameMode = 'Windows Game Mode'
        gpuList = '{0}.'
        driverAge = '{0}: version {1}, from {2} ({3} days ago).'
        driverOld = 'Older than 6 months: update it with your vendor''s app (better performance, fixes for new games).'
        oneModule = 'A single memory module ({0} GB): it usually runs in one channel, and integrated graphics lose a lot. Two equal modules run in dual channel.'
        twoModules = '{0} modules: they normally run in dual channel.'
        soldered = 'The memory looks soldered to the board ({0}); the maker chose the channels and they cannot be changed.'
        onAcGame = 'On the charger: good for gaming.'
        onBatteryGame = 'On battery: the laptop limits its power. Plug in the charger to play.'
        hybridAdvice = 'There are two GPUs. Choose "High performance" for each game in Settings > Display > Graphics (ms-settings:display-advancedgraphics).'
        vbsOnGame = 'On. It protects the Windows kernel and costs some performance in a few games. GuildaOS never turns it off; if you decide to, it is in Windows Security > Device security > Core isolation, and the PC is less protected.'
        vbsOffGame = 'Off.'
        vendorAdvice = 'Install the {0} app for drivers: {1}.'
        vendorManual = 'Download the {0} app from its official site ({1}): it is not in winget.'
        gameModeAdvice = 'On by default in Windows 11. Check it at ms-settings:gaming-gamemode.'
    }
}

function Get-GuildaPerformanceText {
    <# One message in the given language, formatted with its arguments. #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][ValidateSet('es', 'en')][string]$Language,
        [Parameter(Mandatory)][string]$Key,
        [object[]]$Argument = @()
    )
    $t = $script:Text[$Language][$Key]
    if ($null -eq $t) { throw "No text '$Key'." }
    if ($Argument.Count) { $t -f $Argument } else { $t }
}

function Get-GuildaPerformanceLanguage {
    <# es for Spanish or Catalan Windows, en otherwise. #>
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Culture = [Globalization.CultureInfo]::CurrentUICulture.Name)
    if ($Culture -match '^(es|ca)(-|$)') { 'es' } else { 'en' }
}

function Get-GuildaPerformanceDataRoot {
    <# %LOCALAPPDATA%\GuildaOS: per user, so one user's journal never changes another's PC state. #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    $base = [Environment]::GetFolderPath('LocalApplicationData')
    if (-not $base) { $base = Join-Path ([IO.Path]::GetTempPath()) 'guilda-localappdata' }
    Join-Path $base 'GuildaOS'
}

function Read-GuildaJsonFile {
    <# A JSON file as a hashtable, or -Default when it does not exist. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, $Default = $null)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $Default }
    Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable
}

function Write-GuildaJsonFile {
    <# Writes JSON atomically: a temporary file next to it, then a move. #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Internal helper; callers ask ShouldProcess.')]
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$Value)
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Path $dir -Force }
    $tmp = "$Path.tmp"
    ConvertTo-Json -InputObject $Value -Depth 8 | Set-Content -LiteralPath $tmp -Encoding utf8
    Move-Item -LiteralPath $tmp -Destination $Path -Force
}

# =================================================================================================
# Health report (E1) - read-only
# =================================================================================================

function Get-GuildaHealthInventory {
    <#
    .SYNOPSIS
        Reads what the health report needs from this Windows PC. Read-only; each probe that fails gives $null.
    .DESCRIPTION
        Boot times come from the Microsoft-Windows-Diagnostics-Performance/Operational log (event 100, and
        101-110 for what delayed the boot); reading it may need an elevated PowerShell. Crashes come from
        the Application log (event 1000) of the last 30 days. Nothing is changed.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()
    if (-not $IsWindows) { throw 'The health report reads Windows (CIM, event logs, powercfg).' }
    function Read-Probe([scriptblock]$Probe) { try { & $Probe } catch { $null } }
    $perfLog = 'Microsoft-Windows-Diagnostics-Performance/Operational'

    $boots = @(Read-Probe {
            Get-WinEvent -FilterHashtable @{ LogName = $perfLog; Id = 100 } -MaxEvents 5 | ForEach-Object {
                $d = @{}; foreach ($n in ([xml]$_.ToXml()).Event.EventData.Data) { $d[$n.Name] = $n.'#text' }
                @{ At = $_.TimeCreated.ToUniversalTime().ToString('o'); BootTimeMs = [int64]$d['BootTime'] }
            }
        } | Where-Object { $_ })
    $degraders = @(Read-Probe {
            Get-WinEvent -FilterHashtable @{ LogName = $perfLog; Id = 101..110; StartTime = (Get-Date).AddDays(-30) } -MaxEvents 50 | ForEach-Object {
                $d = @{}; foreach ($n in ([xml]$_.ToXml()).Event.EventData.Data) { $d[$n.Name] = $n.'#text' }
                $name = @($d['FriendlyName'], $d['Name'], $d['FileName']) | Where-Object { $_ } | Select-Object -First 1
                if ($name) { @{ Name = [string]$name; DegradationMs = [int64]($d['DegradationTime'] ?? 0) } }
            }
        } | Where-Object { $_ })
    $os = Read-Probe { Get-CimInstance -ClassName Win32_OperatingSystem }
    $volumes = @(Read-Probe { Get-CimInstance -ClassName Win32_LogicalDisk -Filter 'DriveType=3' } | Where-Object { $_ -and $_.Size } | ForEach-Object {
            @{ Drive = [string]$_.DeviceID; SizeGB = [math]::Round($_.Size / 1GB, 1); FreeGB = [math]::Round($_.FreeSpace / 1GB, 1) }
        })
    $battery = @(Read-Probe { Get-CimInstance -ClassName Win32_Battery } | Where-Object { $_ })
    $scheme = Read-Probe { Get-GuildaActivePowerScheme }
    $stability = Read-Probe { (Get-CimInstance -ClassName Win32_ReliabilityStabilityMetrics | Sort-Object TimeGenerated -Descending | Select-Object -First 1).SystemStabilityIndex }
    $crashes = @(Read-Probe {
            Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Id = 1000; StartTime = (Get-Date).AddDays(-30) } -MaxEvents 500 |
                ForEach-Object { [string]$_.Properties[0].Value } | Group-Object | Sort-Object Count -Descending | Select-Object -First 5 |
                ForEach-Object { @{ Name = $_.Name; Count = $_.Count } }
        } | Where-Object { $_ })
    $lastUpdate = Read-Probe { (Get-HotFix | Where-Object InstalledOn | Sort-Object InstalledOn -Descending | Select-Object -First 1).InstalledOn }
    $pending = Read-Probe {
        (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') -or
        (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending')
    }
    $top = @(Read-Probe { Get-Process | Sort-Object WorkingSet64 -Descending | Select-Object -First 6 } | Where-Object { $_ } | ForEach-Object {
            @{ Name = [string]$_.ProcessName; MemoryMB = [math]::Round($_.WorkingSet64 / 1MB) }
        })

    @{
        Boots           = $boots
        BootDegraders   = $degraders
        MemoryTotalGB   = if ($os) { [math]::Round($os.TotalVisibleMemorySize / 1MB, 1) } else { $null }
        MemoryFreeGB    = if ($os) { [math]::Round($os.FreePhysicalMemory / 1MB, 1) } else { $null }
        CommitTotalGB   = if ($os) { [math]::Round($os.TotalVirtualMemorySize / 1MB, 1) } else { $null }
        CommitFreeGB    = if ($os) { [math]::Round($os.FreeVirtualMemory / 1MB, 1) } else { $null }
        UptimeDays      = if ($os) { [math]::Floor(((Get-Date) - $os.LastBootUpTime).TotalDays) } else { $null }
        Volumes         = $volumes
        HasBattery      = $battery.Count -gt 0
        # Win32_Battery.BatteryStatus 2: "The system has access to AC so no battery is being discharged".
        OnAc            = if ($battery.Count) { [int]$battery[0].BatteryStatus -eq 2 } else { $true }
        PowerScheme     = if ($scheme) { $scheme.Name } else { $null }
        StabilityIndex  = if ($null -ne $stability) { [math]::Round([double]$stability, 1) } else { $null }
        Crashes         = $crashes
        LastUpdateDays  = if ($lastUpdate) { [math]::Floor(((Get-Date) - [datetime]$lastUpdate).TotalDays) } else { $null }
        PendingReboot   = $pending
        StartupItems    = @(Read-Probe { Get-GuildaStartupItem } | Where-Object { $_ } | ForEach-Object {
                @{ Name = $_.Name; Location = $_.Location; Enabled = $_.Enabled }
            })
        TopProcesses    = $top
        Backup          = Read-Probe { Get-GuildaBackupSummary }
    }
}

function Get-GuildaBackupSummary {
    <# What the health report needs from the backup files (Guilda.Backup.psm1 writes them): configured, age. #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([datetime]$Now = (Get-Date))
    $root = Get-GuildaPerformanceDataRoot
    $config = Read-GuildaJsonFile -Path (Join-Path $root 'backup.json') -Default @{}
    $state = Read-GuildaJsonFile -Path (Join-Path $root 'backup-state.json') -Default @{}
    $last = if ($state.ContainsKey('LastSuccess')) { [datetime]$state.LastSuccess } else { $null }
    @{
        Configured = [bool]($config.ContainsKey('Destination') -and $config.Destination)
        AgeDays    = if ($last) { [math]::Floor(($Now.ToUniversalTime() - $last.ToUniversalTime()).TotalDays) } else { $null }
    }
}

function Get-GuildaHealthCheck {
    <#
    .SYNOPSIS
        Turns a health inventory (Get-GuildaHealthInventory) into checks: Id, Title, Status (Ok, Info,
        Warn) and Detail, with the advice in the detail. Pure: no Windows calls, so it is tested anywhere.
    .NOTES
        Thresholds (ADR-0022): boot over 30 s is worth a look and over 60 s is slow; more than 8 enabled
        startup apps is many and more than 15 too many; under 15 % free memory, over 90 % commit, under
        20 % / 10 % free disk, 14 days without a restart and 45 days without an update are flagged.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject[]])]
    param(
        [Parameter(Mandatory)][hashtable]$Inventory,
        [ValidateSet('es', 'en')][string]$Language = (Get-GuildaPerformanceLanguage)
    )
    $inv = $Inventory
    $lang = $Language
    function Get-Msg([string]$Key, [object[]]$Arg = @()) { Get-GuildaPerformanceText -Language $lang -Key $Key -Argument $Arg }
    $out = [Collections.Generic.List[pscustomobject]]::new()
    function Add-Check([string]$Id, [string]$Status, [string]$Detail, [string]$Title = (Get-Msg $Id)) {
        $out.Add([pscustomobject]@{ Id = $Id; Title = $Title; Status = $Status; Detail = $Detail })
    }

    $boots = @($inv['Boots'] | Where-Object { $_ })
    if ($boots.Count) {
        $s = [math]::Round($boots[0].BootTimeMs / 1000)
        if ($s -gt 60) { Add-Check 'boot' 'Warn' "$(Get-Msg 'bootTime' @($s)) $(Get-Msg 'bootSlow')" }
        elseif ($s -gt 30) { Add-Check 'boot' 'Info' "$(Get-Msg 'bootTime' @($s)) $(Get-Msg 'bootSlow')" }
        else { Add-Check 'boot' 'Ok' (Get-Msg 'bootTime' @($s)) }
    } else { Add-Check 'boot' 'Info' (Get-Msg 'bootNone') }

    $deg = @($inv['BootDegraders'] | Where-Object { $_ } | Group-Object { $_.Name } | ForEach-Object {
            @{ Name = $_.Name; Ms = ($_.Group | Measure-Object -Property DegradationMs -Sum).Sum }
        } | Sort-Object { $_.Ms } -Descending | Select-Object -First 3)
    if ($deg.Count) { Add-Check 'bootDegrade' 'Info' (Get-Msg 'degraders' @((($deg | ForEach-Object { "$($_.Name) (+$([math]::Round($_.Ms / 1000, 1)) s)" }) -join ', '))) }

    if ($inv.ContainsKey('StartupItems')) {
        $on = @($inv['StartupItems'] | Where-Object { $_ -and $_.Enabled })
        $names = if ($on.Count) { ($on.Name | Select-Object -First 12) -join ', ' } else { '-' }
        $d = Get-Msg 'startupCount' @($on.Count, $names)
        if ($on.Count -gt 15) { Add-Check 'startup' 'Warn' "$d $(Get-Msg 'startupMany')" }
        elseif ($on.Count -gt 8) { Add-Check 'startup' 'Info' "$d $(Get-Msg 'startupMany')" }
        else { Add-Check 'startup' 'Ok' $d }
    }

    if ($inv['MemoryTotalGB']) {
        $pct = [math]::Round(100 * $inv['MemoryFreeGB'] / $inv['MemoryTotalGB'])
        $d = Get-Msg 'memFree' @($inv['MemoryFreeGB'], $inv['MemoryTotalGB'], $pct)
        if ($pct -lt 15) { Add-Check 'memory' 'Warn' "$d $(Get-Msg 'memLow')" } else { Add-Check 'memory' 'Ok' $d }
    } else { Add-Check 'memory' 'Info' (Get-Msg 'unknown') }
    if ($inv['CommitTotalGB']) {
        $used = [math]::Round(100 * (1 - $inv['CommitFreeGB'] / $inv['CommitTotalGB']))
        if ($used -gt 90) { Add-Check 'commit' 'Warn' "$(Get-Msg 'commitUse' @($used)) $(Get-Msg 'commitHigh')" }
        else { Add-Check 'commit' 'Ok' (Get-Msg 'commitUse' @($used)) }
    }

    foreach ($v in @($inv['Volumes'] | Where-Object { $_ -and $_.SizeGB })) {
        $pct = [math]::Round(100 * $v.FreeGB / $v.SizeGB)
        $d = Get-Msg 'diskFree' @($v.FreeGB, $v.SizeGB, $pct)
        $title = Get-Msg 'disk' @($v.Drive)
        if ($pct -lt 10) { Add-Check "disk:$($v.Drive)" 'Warn' "$d $(Get-Msg 'diskLow')" $title }
        elseif ($pct -lt 20) { Add-Check "disk:$($v.Drive)" 'Info' "$d $(Get-Msg 'diskLow')" $title }
        else { Add-Check "disk:$($v.Drive)" 'Ok' $d $title }
    }

    if ($null -ne $inv['UptimeDays']) {
        if ($inv['UptimeDays'] -ge 14) { Add-Check 'uptime' 'Info' "$(Get-Msg 'uptimeDays' @($inv['UptimeDays'])) $(Get-Msg 'uptimeLong')" }
        else { Add-Check 'uptime' 'Ok' (Get-Msg 'uptimeDays' @($inv['UptimeDays'])) }
    }
    switch ($inv['PendingReboot']) {
        $true { Add-Check 'reboot' 'Warn' (Get-Msg 'rebootYes') }
        $false { Add-Check 'reboot' 'Ok' (Get-Msg 'rebootNo') }
    }

    if ($null -ne $inv['StabilityIndex']) {
        $si = $inv['StabilityIndex']
        if ($si -lt 5) { Add-Check 'stability' 'Warn' "$(Get-Msg 'stabilityIndex' @($si)) $(Get-Msg 'stabilityLow')" }
        elseif ($si -lt 8) { Add-Check 'stability' 'Info' "$(Get-Msg 'stabilityIndex' @($si)) $(Get-Msg 'stabilityLow')" }
        else { Add-Check 'stability' 'Ok' (Get-Msg 'stabilityIndex' @($si)) }
    }
    if ($inv.ContainsKey('Crashes')) {
        $c = @($inv['Crashes'] | Where-Object { $_ })
        if ($c.Count) { Add-Check 'crashes' 'Info' (Get-Msg 'crashList' @((($c | ForEach-Object { "$($_.Name) ($($_.Count))" }) -join ', '))) }
        else { Add-Check 'crashes' 'Ok' (Get-Msg 'crashNone') }
    }

    $scheme = if ($inv['PowerScheme']) { $inv['PowerScheme'] } else { '?' }
    if (-not $inv['HasBattery']) { Add-Check 'power' 'Info' "$(Get-Msg 'noBattery' @($scheme)) $(Get-Msg 'powerAdvice')" }
    elseif ($inv['OnAc']) { Add-Check 'power' 'Info' "$(Get-Msg 'onAc' @($scheme)) $(Get-Msg 'powerAdvice')" }
    else { Add-Check 'power' 'Info' "$(Get-Msg 'onBattery' @($scheme)) $(Get-Msg 'powerAdvice')" }

    if ($null -ne $inv['LastUpdateDays']) {
        if ($inv['LastUpdateDays'] -gt 45) { Add-Check 'updates' 'Warn' "$(Get-Msg 'updateDays' @($inv['LastUpdateDays'])) $(Get-Msg 'updateOld')" }
        else { Add-Check 'updates' 'Ok' (Get-Msg 'updateDays' @($inv['LastUpdateDays'])) }
    }

    if ($inv.ContainsKey('Backup') -and $inv['Backup']) {
        $b = $inv['Backup']
        if (-not $b.Configured) { Add-Check 'backup' 'Info' (Get-Msg 'backupNone') }
        elseif ($null -eq $b.AgeDays) { Add-Check 'backup' 'Warn' (Get-Msg 'backupNever') }
        elseif ($b.AgeDays -gt 7) { Add-Check 'backup' 'Warn' "$(Get-Msg 'backupDays' @($b.AgeDays)) $(Get-Msg 'backupOld')" }
        else { Add-Check 'backup' 'Ok' (Get-Msg 'backupDays' @($b.AgeDays)) }
    }

    $top = @($inv['TopProcesses'] | Where-Object { $_ })
    if ($top.Count) { Add-Check 'topProcesses' 'Info' (Get-Msg 'processList' @((($top | ForEach-Object { "$($_.Name) $($_.MemoryMB) MB" }) -join ', '))) }
    $out.ToArray()
}

# =================================================================================================
# Startup apps (E2)
# =================================================================================================

# Where Windows starts programs at sign-in (Run keys: learn.microsoft.com "Run and RunOnce registry keys"),
# and the StartupApproved key Task Manager and Settings > Apps > Startup use to turn an entry off without
# deleting it. StartupApproved is not documented by Microsoft: its format (first byte even = on, odd = off,
# then a FILETIME) is checked in a VM (docs/verification/2026-12-w11.md).
$script:StartupLocations = [ordered]@{
    UserRun      = @{ Scope = 'User'; Kind = 'Registry'; Key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'; Approved = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run' }
    MachineRun   = @{ Scope = 'Machine'; Kind = 'Registry'; Key = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'; Approved = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run' }
    MachineRun32 = @{ Scope = 'Machine'; Kind = 'Registry'; Key = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'; Approved = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run32' }
    UserFolder   = @{ Scope = 'User'; Kind = 'Folder'; Folder = 'Startup'; Approved = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder' }
    CommonFolder = @{ Scope = 'Machine'; Kind = 'Folder'; Folder = 'CommonStartup'; Approved = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder' }
}

# Entries that keep Windows protected are never turned off (CLAUDE.md: never disable Defender).
$script:ProtectedStartupPattern = 'SecurityHealth|Windows Defender|MsMpEng|Microsoft Defender|WindowsDefender'

function Get-GuildaStartupLocation {
    <# The locations GuildaOS reads, by name. #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param()
    $script:StartupLocations
}

function Get-GuildaStartupEntry {
    <# Backend: the raw entries of one location, as @{ Name; Command }. Mocked in tests. #>
    [CmdletBinding()]
    [OutputType([hashtable[]])]
    param([Parameter(Mandatory)][string]$Location)
    $loc = $script:StartupLocations[$Location]
    if ($loc.Kind -eq 'Registry') {
        if (-not (Test-Path -LiteralPath $loc.Key)) { return @() }
        $item = Get-Item -LiteralPath $loc.Key
        @($item.GetValueNames() | Where-Object { $_ } | ForEach-Object { @{ Name = $_; Command = [string]$item.GetValue($_) } })
    } else {
        $dir = [Environment]::GetFolderPath($loc.Folder)
        if (-not $dir -or -not (Test-Path -LiteralPath $dir)) { return @() }
        @(Get-ChildItem -LiteralPath $dir -File | Where-Object Name -NE 'desktop.ini' | ForEach-Object { @{ Name = $_.Name; Command = $_.FullName } })
    }
}

function Get-GuildaStartupApproved {
    <# Backend: the StartupApproved bytes for one entry, or $null when Windows has none (= on). Mocked in tests. #>
    [CmdletBinding()]
    [OutputType([byte[]])]
    param([Parameter(Mandatory)][string]$Location, [Parameter(Mandatory)][string]$Name)
    $key = $script:StartupLocations[$Location].Approved
    if (-not (Test-Path -LiteralPath $key)) { return $null }
    $v = (Get-Item -LiteralPath $key).GetValue($Name)
    if ($v -is [byte[]]) { , $v } else { $null }
}

function Set-GuildaStartupApproved {
    <# Backend: writes (or with $null removes) the StartupApproved bytes of one entry. Mocked in tests. #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$Location, [Parameter(Mandatory)][string]$Name, [byte[]]$Bytes)
    $key = $script:StartupLocations[$Location].Approved
    if (-not $PSCmdlet.ShouldProcess("$key\$Name", 'Set the startup state')) { return }
    if ($null -eq $Bytes) {
        if (Test-Path -LiteralPath $key) { Remove-ItemProperty -LiteralPath $key -Name $Name -ErrorAction SilentlyContinue }
        return
    }
    if (-not (Test-Path -LiteralPath $key)) { $null = New-Item -Path $key -Force }
    $null = New-ItemProperty -LiteralPath $key -Name $Name -PropertyType Binary -Value $Bytes -Force
}

function Test-GuildaIsAdmin {
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    if (-not $IsWindows) { return $false }
    ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-GuildaStartupEnabled {
    <# An entry is on unless StartupApproved says off: its first byte is odd (0x03, 0x07...). #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowNull()][byte[]]$Approved)
    ($null -eq $Approved) -or ($Approved.Length -eq 0) -or (($Approved[0] -band 1) -eq 0)
}

function ConvertTo-GuildaStartupApproved {
    <# The 12 bytes Task Manager writes: 0x02 (on) or 0x03 (off), three zero bytes, then the FILETIME of the change. #>
    [CmdletBinding()]
    [OutputType([byte[]])]
    param([Parameter(Mandatory)][bool]$Enabled, [datetime]$At = (Get-Date))
    $bytes = [byte[]]::new(12)
    $bytes[0] = if ($Enabled) { 2 } else { 3 }
    [BitConverter]::GetBytes($At.ToFileTimeUtc()).CopyTo($bytes, 4)
    , $bytes
}

function Get-GuildaStartupItem {
    <#
    .SYNOPSIS
        The programs that start when you sign in: name, location, command, scope and whether they are on.
        Read-only. Scheduled tasks and services are not listed (GuildaOS does not change them here).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject[]])]
    param()
    foreach ($location in $script:StartupLocations.Keys) {
        $loc = $script:StartupLocations[$location]
        foreach ($e in @(Get-GuildaStartupEntry -Location $location)) {
            $approved = Get-GuildaStartupApproved -Location $location -Name $e.Name
            [pscustomobject]@{
                Name      = $e.Name
                Location  = $location
                Scope     = $loc.Scope
                Command   = $e.Command
                Enabled   = Test-GuildaStartupEnabled -Approved $approved
                Protected = ("$($e.Name) $($e.Command)" -match $script:ProtectedStartupPattern)
            }
        }
    }
}

function Get-GuildaStartupJournalPath {
    [CmdletBinding()]
    [OutputType([string])]
    param()
    Join-Path (Get-GuildaPerformanceDataRoot) 'startup-journal.json'
}

function Set-GuildaStartupItem {
    <#
    .SYNOPSIS
        Turns a startup app on or off the way Settings > Apps > Startup does, and records the previous state
        so 'Undo-GuildaStartupChange' (guilda startup undo) can put it back.
    .DESCRIPTION
        The program is not deleted or uninstalled, and its Run entry stays: only the StartupApproved state
        changes. Apps for all users (Machine scope) need an elevated PowerShell. Windows Security entries
        are refused.
    .EXAMPLE
        Set-GuildaStartupItem -Name Spotify -Enabled $false
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][bool]$Enabled,
        [ValidateSet('UserRun', 'MachineRun', 'MachineRun32', 'UserFolder', 'CommonFolder')][string]$Location
    )
    $matches_ = @(Get-GuildaStartupItem | Where-Object { $_.Name -eq $Name -and (-not $Location -or $_.Location -eq $Location) })
    if ($matches_.Count -eq 0) { throw "No startup app named '$Name'. See the list with Get-GuildaStartupItem (guilda startup list)." }
    if ($matches_.Count -gt 1) { throw "'$Name' starts from several places ($(($matches_.Location) -join ', ')): add -Location." }
    $item = $matches_[0]
    if ($item.Protected) { throw "'$Name' belongs to Windows Security: GuildaOS never turns it off." }
    if ($item.Scope -eq 'Machine' -and -not (Test-GuildaIsAdmin)) { throw "'$Name' starts for every user: run this in an elevated PowerShell." }
    if ($item.Enabled -eq $Enabled) {
        return [pscustomobject]@{ Name = $Name; Location = $item.Location; Enabled = $Enabled; Changed = $false; JournalId = $null }
    }
    $before = Get-GuildaStartupApproved -Location $item.Location -Name $Name
    $after = ConvertTo-GuildaStartupApproved -Enabled $Enabled
    if (-not $PSCmdlet.ShouldProcess("$Name ($($item.Location))", $(if ($Enabled) { 'Turn the startup app on' } else { 'Turn the startup app off' }))) { return }

    $journalPath = Get-GuildaStartupJournalPath
    $journal = @(Read-GuildaJsonFile -Path $journalPath -Default @())
    $id = [guid]::NewGuid().ToString('N').Substring(0, 8)
    $entry = @{
        Id = $id; At = (Get-Date).ToUniversalTime().ToString('o'); Name = $Name; Location = $item.Location; Enabled = $Enabled
        Before = if ($null -ne $before) { [Convert]::ToBase64String($before) } else { $null }; Undone = $false
    }
    # Journal first: if the write below fails, undo restores what is already there.
    Write-GuildaJsonFile -Path $journalPath -Value @(@($journal | Select-Object -Last 199) + $entry)
    Set-GuildaStartupApproved -Location $item.Location -Name $Name -Bytes $after -Confirm:$false
    [pscustomobject]@{ Name = $Name; Location = $item.Location; Enabled = $Enabled; Changed = $true; JournalId = $id }
}

function Get-GuildaStartupChange {
    <# The startup changes GuildaOS made for this user, newest first. #>
    [CmdletBinding()]
    [OutputType([pscustomobject[]])]
    param()
    $journal = @(Read-GuildaJsonFile -Path (Get-GuildaStartupJournalPath) -Default @())
    [array]::Reverse($journal)
    $journal | ForEach-Object { [pscustomobject]$_ }
}

function Undo-GuildaStartupChange {
    <#
    .SYNOPSIS
        Puts a startup app back as it was before a change (the last one, or -Id from Get-GuildaStartupChange).
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param([string]$Id)
    $journalPath = Get-GuildaStartupJournalPath
    $journal = @(Read-GuildaJsonFile -Path $journalPath -Default @())
    $open = @($journal | Where-Object { -not $_.Undone -and (-not $Id -or $_.Id -eq $Id) })
    if ($open.Count -eq 0) { throw $(if ($Id) { "No startup change '$Id' to undo." } else { 'No startup change to undo.' }) }
    $entry = $open[-1]
    # The journal is a user-writable file: check every field before it is used to write anything.
    if (-not ($entry.Location -is [string] -and $script:StartupLocations.Contains($entry.Location))) { throw "Startup change '$($entry.Id)' has an unknown location." }
    if (-not @(Get-GuildaStartupEntry -Location $entry.Location | Where-Object { $_.Name -eq $entry.Name })) { throw "'$($entry.Name)' is no longer a startup entry in $($entry.Location): nothing to restore." }
    if ($entry.Name -match $script:ProtectedStartupPattern) { throw "'$($entry.Name)' is a Windows Security entry: GuildaOS does not change it." }
    $bytes = if ($entry.Before) { [Convert]::FromBase64String($entry.Before) } else { $null }
    if ($null -ne $bytes -and $bytes.Length -ne 12) { throw "Startup change '$($entry.Id)' has an invalid saved value." }
    if ($script:StartupLocations[$entry.Location].Scope -eq 'Machine' -and -not (Test-GuildaIsAdmin)) { throw "'$($entry.Name)' starts for every user: undo it in an elevated PowerShell." }
    if (-not $PSCmdlet.ShouldProcess("$($entry.Name) ($($entry.Location))", 'Restore the startup state')) { return }
    Set-GuildaStartupApproved -Location $entry.Location -Name $entry.Name -Bytes $bytes -Confirm:$false
    $entry.Undone = $true
    Write-GuildaJsonFile -Path $journalPath -Value $journal
    [pscustomobject]@{ Name = $entry.Name; Location = $entry.Location; Id = $entry.Id; Enabled = Test-GuildaStartupEnabled -Approved $bytes }
}

# =================================================================================================
# Power schemes (E3, G2) - powercfg, documented options only
# =================================================================================================

# The High performance scheme (powercfg alias SCHEME_MIN). Many laptops with Modern Standby only have
# Balanced; then GuildaOS points to the power mode in Settings, which has no documented command.
$script:HighPerformanceScheme = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'

function Invoke-GuildaPowerCfg {
    <# Backend: runs powercfg.exe and returns its output lines. Mocked in tests. #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory)][string[]]$Arguments)
    $out = & powercfg.exe @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) { throw "powercfg $($Arguments -join ' ') failed: $out" }
    @($out | ForEach-Object { [string]$_ })
}

function ConvertFrom-GuildaPowerCfgLine {
    <# Guid and name from a 'Power Scheme GUID: <guid>  (<name>)' line, in any Windows language. #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([string]$Line)
    if ($Line -match '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})\s*\(([^)]*)\)(\s*\*)?') {
        @{ Guid = $Matches[1].ToLowerInvariant(); Name = $Matches[2].Trim(); Active = [bool]$Matches[3] }
    }
}

function Get-GuildaPowerScheme {
    <# The power schemes on this PC (powercfg /list). #>
    [CmdletBinding()]
    [OutputType([hashtable[]])]
    param()
    @(Invoke-GuildaPowerCfg -Arguments '/list' | ForEach-Object { ConvertFrom-GuildaPowerCfgLine -Line $_ } | Where-Object { $_ })
}

function Get-GuildaActivePowerScheme {
    <# The active power scheme (powercfg /getactivescheme). #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()
    @(Invoke-GuildaPowerCfg -Arguments '/getactivescheme' | ForEach-Object { ConvertFrom-GuildaPowerCfgLine -Line $_ } | Where-Object { $_ }) | Select-Object -First 1
}

# =================================================================================================
# Game session (G2)
# =================================================================================================

# Never closed by a game session, whatever the configuration says.
$script:NeverClose = @(
    'explorer', 'csrss', 'wininit', 'winlogon', 'services', 'lsass', 'smss', 'svchost', 'dwm', 'System', 'Idle', 'MsMpEng',
    'SecurityHealthService', 'SecurityHealthSystray', 'audiodg', 'fontdrvhost', 'sihost', 'ctfmon', 'taskhostw', 'RuntimeBroker',
    'pwsh', 'powershell', 'WindowsTerminal', 'conhost', 'OpenConsole', 'guilda', 'guilda-core', 'Guilda.Ui.Shell', 'GuildaPrivSvc'
)

function Get-GuildaGameModeConfigPath {
    [CmdletBinding()]
    [OutputType([string])]
    param()
    Join-Path (Get-GuildaPerformanceDataRoot) 'gamemode.json'
}

function Get-GuildaGameModeConfig {
    <#
    .SYNOPSIS
        The game session settings: CloseApps (process names to close politely), PowerPlan (switch to High
        performance when it exists) and PauseOneDrive. Defaults when the file does not exist.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([string]$Path = (Get-GuildaGameModeConfigPath))
    $c = @{ CloseApps = @(); PowerPlan = $true; PauseOneDrive = $true }
    $file = Read-GuildaJsonFile -Path $Path -Default @{}
    foreach ($k in @($c.Keys)) { if ($file.ContainsKey($k)) { $c[$k] = $file[$k] } }
    $c.CloseApps = @($c.CloseApps | Where-Object { $_ -is [string] -and $_ -match '^[A-Za-z0-9 ._-]{1,64}$' } | ForEach-Object { $_ -replace '\.exe$', '' } |
            Where-Object { $_ -notin $script:NeverClose })
    $c
}

function Get-GuildaGameModeStatePath {
    [CmdletBinding()]
    [OutputType([string])]
    param()
    Join-Path (Get-GuildaPerformanceDataRoot) 'gamemode-state.json'
}

function Get-GuildaGameModeStatus {
    <# Whether a game session is on, since when, and what it changed. #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()
    $s = Read-GuildaJsonFile -Path (Get-GuildaGameModeStatePath)
    if ($s) { [pscustomobject]@{ Active = $true; Since = $s.Since; PreviousScheme = $s.PreviousScheme; OneDriveStopped = $s.OneDriveStopped; Closed = @($s.Closed) } }
    else { [pscustomobject]@{ Active = $false; Since = $null; PreviousScheme = $null; OneDriveStopped = $false; Closed = @() } }
}

function Get-GuildaOneDrivePath {
    <# Backend: the per-user OneDrive.exe, or $null. #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    foreach ($p in @((Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Microsoft\OneDrive\OneDrive.exe'), (Join-Path ${env:ProgramFiles} 'Microsoft OneDrive\OneDrive.exe'))) {
        if ($p -and (Test-Path -LiteralPath $p)) { return $p }
    }
    $null
}

function Get-GuildaRunningProcess {
    <# Backend: running processes of the current user session with that name. Mocked in tests. #>
    [CmdletBinding()]
    [OutputType([System.Diagnostics.Process[]])]
    param([Parameter(Mandatory)][string]$Name)
    @(Get-Process -Name $Name -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq [Diagnostics.Process]::GetCurrentProcess().SessionId })
}

function Close-GuildaProcessPolitely {
    <# Backend: asks a program to close its window (like clicking X); never kills it. Mocked in tests. #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Name)
    $closed = $false
    foreach ($p in @(Get-GuildaRunningProcess -Name $Name)) {
        if ($PSCmdlet.ShouldProcess("$Name ($($p.Id))", 'Close the window') -and $p.MainWindowHandle -ne [IntPtr]::Zero) { $closed = $p.CloseMainWindow() -or $closed }
    }
    $closed
}

function Start-GuildaExecutable {
    <# Backend: starts a program with arguments, without waiting. Mocked in tests. #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$FilePath, [string]$ArgumentList = '')
    if ($PSCmdlet.ShouldProcess($FilePath, "Start $ArgumentList")) {
        if ($ArgumentList) { Start-Process -FilePath $FilePath -ArgumentList $ArgumentList } else { Start-Process -FilePath $FilePath }
    }
}

function Start-GuildaGameMode {
    <#
    .SYNOPSIS
        Starts a game session: the High performance power plan (if this PC has it), OneDrive paused, and the
        programs you listed in gamemode.json asked to close. Stop-GuildaGameMode puts everything back.
    .DESCRIPTION
        Windows' own Game Mode and its "Do not disturb while playing" rule stay as they are: they already
        work on their own. Nothing is killed and no service is touched. The state is saved before each
        change, so Stop-GuildaGameMode also works after a crash or a restart.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param([hashtable]$Config = (Get-GuildaGameModeConfig))
    $statePath = Get-GuildaGameModeStatePath
    if (Test-Path -LiteralPath $statePath) { return (Get-GuildaGameModeStatus) }
    if (-not $PSCmdlet.ShouldProcess('this PC', 'Start a game session')) { return }
    $state = @{ Since = (Get-Date).ToUniversalTime().ToString('o'); PreviousScheme = $null; OneDriveStopped = $false; Closed = @(); Notes = @() }
    Write-GuildaJsonFile -Path $statePath -Value $state

    if ($Config.PowerPlan) {
        $active = Get-GuildaActivePowerScheme
        $high = @(Get-GuildaPowerScheme | Where-Object Guid -EQ $script:HighPerformanceScheme)
        if ($high.Count -and $active -and $active.Guid -ne $script:HighPerformanceScheme) {
            $state.PreviousScheme = $active.Guid
            Write-GuildaJsonFile -Path $statePath -Value $state
            $null = Invoke-GuildaPowerCfg -Arguments '/setactive', $script:HighPerformanceScheme
        } elseif (-not $high.Count) { $state.Notes += 'no-high-performance-scheme' }
    }
    if ($Config.PauseOneDrive) {
        $od = Get-GuildaOneDrivePath
        if ($od -and @(Get-GuildaRunningProcess -Name 'OneDrive').Count) {
            $state.OneDriveStopped = $true
            Write-GuildaJsonFile -Path $statePath -Value $state
            Start-GuildaExecutable -FilePath $od -ArgumentList '/shutdown' -Confirm:$false
        }
    }
    foreach ($name in @($Config.CloseApps)) {
        if (Close-GuildaProcessPolitely -Name $name -Confirm:$false) { $state.Closed += $name }
    }
    Write-GuildaJsonFile -Path $statePath -Value $state
    $status = Get-GuildaGameModeStatus
    $status | Add-Member -NotePropertyName Notes -NotePropertyValue @($state.Notes) -PassThru
}

function Stop-GuildaGameMode {
    <#
    .SYNOPSIS
        Ends the game session: the previous power plan comes back and OneDrive starts again. Programs that
        were closed are not reopened (open them yourself if you want them).
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param()
    $statePath = Get-GuildaGameModeStatePath
    $state = Read-GuildaJsonFile -Path $statePath
    if (-not $state) { return [pscustomobject]@{ Active = $false; Restored = @() } }
    if (-not $PSCmdlet.ShouldProcess('this PC', 'End the game session')) { return }
    $restored = @()
    if ($state.PreviousScheme -and $state.PreviousScheme -match '^[0-9a-f-]{36}$') {
        if (@(Get-GuildaPowerScheme | Where-Object Guid -EQ $state.PreviousScheme).Count) {
            $null = Invoke-GuildaPowerCfg -Arguments '/setactive', $state.PreviousScheme
            $restored += 'power'
        }
    }
    if ($state.OneDriveStopped) {
        $od = Get-GuildaOneDrivePath
        if ($od) { Start-GuildaExecutable -FilePath $od -ArgumentList '/background' -Confirm:$false; $restored += 'onedrive' }
    }
    Remove-Item -LiteralPath $statePath -Force
    [pscustomobject]@{ Active = $false; Restored = $restored }
}

# =================================================================================================
# Frame-time benchmark with PresentMon (G3)
# =================================================================================================

function Get-GuildaPresentMonPin {
    <# The pinned PresentMon release (presentmon.psd1): version, URL, SHA-256 and expected signer. #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()
    Import-PowerShellDataFile -LiteralPath (Join-Path $PSScriptRoot 'presentmon.psd1')
}

function Get-GuildaPresentMonPath {
    [CmdletBinding()]
    [OutputType([string])]
    param([hashtable]$Pin = (Get-GuildaPresentMonPin))
    Join-Path (Get-GuildaPerformanceDataRoot) "tools\PresentMon\$($Pin.FileName)"
}

function Install-GuildaPresentMon {
    <#
    .SYNOPSIS
        Downloads Intel's PresentMon console app (MIT) to %LOCALAPPDATA%\GuildaOS\tools, checks its SHA-256
        against the pin and its Authenticode signature (Intel Corporation), and returns its path.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([string])]
    param([hashtable]$Pin = (Get-GuildaPresentMonPin))
    $path = Get-GuildaPresentMonPath -Pin $Pin
    if ((Test-Path -LiteralPath $path) -and (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -eq $Pin.Sha256) { return $path }
    if (-not $PSCmdlet.ShouldProcess($Pin.Url, 'Download PresentMon')) { return $path }
    $dir = Split-Path -Parent $path
    $null = New-Item -ItemType Directory -Path $dir -Force
    $tmp = "$path.download"
    Invoke-WebRequest -Uri $Pin.Url -OutFile $tmp -UseBasicParsing
    $hash = (Get-FileHash -LiteralPath $tmp -Algorithm SHA256).Hash
    if ($hash -ne $Pin.Sha256) { Remove-Item -LiteralPath $tmp -Force; throw "PresentMon download has SHA-256 $hash, expected $($Pin.Sha256). Nothing was installed." }
    $sig = Get-AuthenticodeSignature -LiteralPath $tmp
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch [regex]::Escape($Pin.Signer)) {
        Remove-Item -LiteralPath $tmp -Force
        throw "PresentMon is not validly signed by $($Pin.Signer) ($($sig.Status)). Nothing was installed."
    }
    Move-Item -LiteralPath $tmp -Destination $path -Force
    $path
}

function ConvertFrom-GuildaPresentMonCsv {
    <#
    .SYNOPSIS
        Frame times (ms) of one process from a PresentMon CSV, and the summary: frames, average FPS, 1 % low
        and 0.1 % low FPS (from the 99th and 99.9th percentile frame times) and the median.
    .DESCRIPTION
        PresentMon 2.x writes FrameTime (or MsBetweenAppStart); 1.x and --v1_metrics write MsBetweenPresents.
        The first column found is used. Rows with NA or non-positive values are skipped.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$ProcessName
    )
    $rows = @(Import-Csv -LiteralPath $Path)
    if ($rows.Count -eq 0) { throw 'PresentMon recorded no frames: was the game running and in front, under that exact process name?' }
    $columns = $rows[0].PSObject.Properties.Name
    $col = @('FrameTime', 'MsBetweenAppStart', 'MsBetweenPresents') | Where-Object { $_ -in $columns } | Select-Object -First 1
    if (-not $col) { throw "The CSV has no frame time column (FrameTime, MsBetweenAppStart or MsBetweenPresents)." }
    if ($ProcessName -and 'Application' -in $columns) {
        $want = $ProcessName -replace '\.exe$', ''
        $rows = @($rows | Where-Object { ($_.Application -replace '\.exe$', '') -eq $want })
    }
    $culture = [Globalization.CultureInfo]::InvariantCulture
    $ms = [Collections.Generic.List[double]]::new()
    foreach ($r in $rows) {
        $v = 0.0
        if ([double]::TryParse([string]$r.$col, [Globalization.NumberStyles]::Float, $culture, [ref]$v) -and $v -gt 0) { $ms.Add($v) }
    }
    Get-GuildaFrameTimeSummary -FrameTimeMs $ms.ToArray() -Column $col
}

function Get-GuildaFrameTimeSummary {
    <# Summary of a list of frame times in ms (nearest-rank percentiles). #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][AllowEmptyCollection()][double[]]$FrameTimeMs, [string]$Column = 'FrameTime')
    if ($FrameTimeMs.Count -lt 10) { throw "Too few frames ($($FrameTimeMs.Count)) for a measurement: record for longer while playing." }
    $sorted = [double[]]($FrameTimeMs | Sort-Object)
    function Get-Rank([double]$P) { $sorted[[math]::Min($sorted.Count - 1, [math]::Max(0, [int][math]::Ceiling($P * $sorted.Count) - 1))] }
    $mean = ($sorted | Measure-Object -Average).Average
    [pscustomobject]@{
        Frames      = $sorted.Count
        Column      = $Column
        AvgFps      = [math]::Round(1000 / $mean, 1)
        MedianFps   = [math]::Round(1000 / (Get-Rank 0.5), 1)
        Low1Fps     = [math]::Round(1000 / (Get-Rank 0.99), 1)
        Low01Fps    = [math]::Round(1000 / (Get-Rank 0.999), 1)
        AvgFrameMs  = [math]::Round($mean, 2)
        P99FrameMs  = [math]::Round((Get-Rank 0.99), 2)
    }
}

function Compare-GuildaBenchResult {
    <# Percentage change from one measurement to another: positive is better (more FPS). #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)]$Before, [Parameter(Mandatory)]$After)
    function Get-Change([double]$A, [double]$B) { if ($A -eq 0) { $null } else { [math]::Round(100 * ($B - $A) / $A, 1) } }
    [pscustomobject]@{
        AvgFps    = Get-Change $Before.AvgFps $After.AvgFps
        Low1Fps   = Get-Change $Before.Low1Fps $After.Low1Fps
        MedianFps = Get-Change $Before.MedianFps $After.MedianFps
        # Under ~3 % is within run-to-run noise for most games: repeat the measurement before deciding.
        Noise     = [math]::Abs((Get-Change $Before.AvgFps $After.AvgFps) ?? 0) -lt 3
    }
}

function Get-GuildaBenchFolder {
    [CmdletBinding()]
    [OutputType([string])]
    param()
    Join-Path (Get-GuildaPerformanceDataRoot) 'bench'
}

function Measure-GuildaGamePerformance {
    <#
    .SYNOPSIS
        Records a game's frame times with PresentMon for -Seconds, saves the summary under a label and
        compares it with the previous measurement of the same game.
    .DESCRIPTION
        Start the game first and play normally during the recording: the same scene each time, so that
        before and after can be compared. PresentMon needs an elevated PowerShell, or your account in the
        "Performance Log Users" group.
    .EXAMPLE
        Measure-GuildaGamePerformance -ProcessName game.exe -Seconds 60 -Label before
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9 ._()-]{1,80}$')][string]$ProcessName,
        [ValidateRange(10, 600)][int]$Seconds = 60,
        [ValidatePattern('^[A-Za-z0-9._-]{1,40}$')][string]$Label = 'run',
        [string]$PresentMonPath
    )
    if (-not $PSCmdlet.ShouldProcess($ProcessName, "Record frame times for $Seconds s")) { return }
    if (-not $PresentMonPath) { $PresentMonPath = Install-GuildaPresentMon }
    $exe = if ($ProcessName -match '\.exe$') { $ProcessName } else { "$ProcessName.exe" }
    $folder = Get-GuildaBenchFolder
    $null = New-Item -ItemType Directory -Path $folder -Force
    $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
    $csv = Join-Path $folder "$stamp-$Label.csv"
    $pmArgs = @('--process_name', $exe, '--output_file', $csv, '--timed', "$Seconds", '--terminate_after_timed', '--no_console_stats',
        '--stop_existing_session', '--session_name', 'GuildaBench')
    & $PresentMonPath @pmArgs | Out-Null
    if (-not (Test-Path -LiteralPath $csv)) { throw 'PresentMon wrote no CSV. Run it in an elevated PowerShell, or add your account to "Performance Log Users".' }
    $summary = ConvertFrom-GuildaPresentMonCsv -Path $csv -ProcessName $exe
    $result = [ordered]@{ Game = $exe; Label = $Label; At = (Get-Date).ToUniversalTime().ToString('o'); Seconds = $Seconds }
    foreach ($p in $summary.PSObject.Properties) { $result[$p.Name] = $p.Value }
    $previous = Get-GuildaBenchResult -ProcessName $exe | Select-Object -First 1
    Write-GuildaJsonFile -Path (Join-Path $folder "$stamp-$Label.json") -Value $result
    $out = [pscustomobject]$result
    if ($previous) { $out | Add-Member -NotePropertyName Change -NotePropertyValue (Compare-GuildaBenchResult -Before $previous -After $out) -PassThru | Add-Member -NotePropertyName PreviousLabel -NotePropertyValue $previous.Label -PassThru }
    else { $out }
}

function Get-GuildaBenchResult {
    <# Saved measurements, newest first (optionally of one game). #>
    [CmdletBinding()]
    [OutputType([pscustomobject[]])]
    param([string]$ProcessName)
    $folder = Get-GuildaBenchFolder
    if (-not (Test-Path -LiteralPath $folder)) { return }
    $want = if ($ProcessName) { ($ProcessName -replace '\.exe$', '') + '.exe' } else { $null }
    Get-ChildItem -LiteralPath $folder -Filter '*.json' | Sort-Object Name -Descending | ForEach-Object {
        $r = Get-Content -LiteralPath $_.FullName -Raw | ConvertFrom-Json
        if (-not $want -or $r.Game -eq $want) { $r }
    }
}

# =================================================================================================
# Gaming advice (G4) - read-only
# =================================================================================================

# The vendor apps that keep graphics drivers up to date. Checked in winget-pkgs on 2026-12-13
# (docs/verification/2026-12-w11.md): Intel's is there; NVIDIA's and AMD's current apps are not.
$script:VendorApps = @{
    Intel  = @{ Name = 'Intel Driver & Support Assistant'; WinGetId = 'Intel.IntelDriverAndSupportAssistant'; Url = 'https://www.intel.com/content/www/us/en/support/detect.html' }
    NVIDIA = @{ Name = 'NVIDIA App'; WinGetId = $null; Url = 'https://www.nvidia.com/en-us/software/nvidia-app/' }
    AMD    = @{ Name = 'AMD Software: Adrenalin Edition'; WinGetId = $null; Url = 'https://www.amd.com/en/support/download/drivers.html' }
}

function Get-GuildaGpuVendor {
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Name)
    switch -Regex ($Name) {
        'NVIDIA|GeForce|Quadro|RTX' { 'NVIDIA'; break }
        'AMD|Radeon' { 'AMD'; break }
        'Intel|Arc' { 'Intel'; break }
        default { $null }
    }
}

function Get-GuildaGamingInventory {
    <# Reads graphics adapters, memory modules, power source and VBS. Read-only; each probe can be $null. #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()
    if (-not $IsWindows) { throw 'The gaming advice reads Windows (CIM).' }
    function Read-Probe([scriptblock]$Probe) { try { & $Probe } catch { $null } }
    $gpus = @(Read-Probe { Get-CimInstance -ClassName Win32_VideoController } | Where-Object { $_ -and $_.Name -notmatch 'Basic Display|Remote Display|Virtual' } | ForEach-Object {
            @{ Name = [string]$_.Name; DriverVersion = [string]$_.DriverVersion; DriverDate = if ($_.DriverDate) { ([datetime]$_.DriverDate).ToString('yyyy-MM-dd') } else { $null } }
        })
    $modules = @(Read-Probe { Get-CimInstance -ClassName Win32_PhysicalMemory } | Where-Object { $_ } | ForEach-Object {
            # FormFactor 8 = DIMM, 12 = SODIMM (socketed); other values on laptops usually mean soldered memory.
            @{ CapacityGB = [math]::Round($_.Capacity / 1GB); FormFactor = [int]$_.FormFactor; Locator = [string]$_.DeviceLocator }
        })
    $battery = @(Read-Probe { Get-CimInstance -ClassName Win32_Battery } | Where-Object { $_ })
    $vbs = Read-Probe { (Get-CimInstance -Namespace 'root/Microsoft/Windows/DeviceGuard' -ClassName Win32_DeviceGuard).VirtualizationBasedSecurityStatus -eq 2 }
    @{
        Gpus          = $gpus
        MemoryModules = $modules
        HasBattery    = $battery.Count -gt 0
        OnAc          = if ($battery.Count) { [int]$battery[0].BatteryStatus -eq 2 } else { $true }
        VbsRunning    = $vbs
    }
}

function Get-GuildaGamingAdvice {
    <#
    .SYNOPSIS
        Advice for gaming on this PC from a gaming inventory: driver age, memory channels, power source,
        hybrid graphics, VBS (explained, never changed), the vendor's driver app and Windows' Game Mode.
        Pure: tested anywhere.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject[]])]
    param(
        [Parameter(Mandatory)][hashtable]$Inventory,
        [ValidateSet('es', 'en')][string]$Language = (Get-GuildaPerformanceLanguage),
        [datetime]$Today = (Get-Date)
    )
    $inv = $Inventory
    $lang = $Language
    function Get-Msg([string]$Key, [object[]]$Arg = @()) { Get-GuildaPerformanceText -Language $lang -Key $Key -Argument $Arg }
    $out = [Collections.Generic.List[pscustomobject]]::new()
    function Add-Check([string]$Id, [string]$Status, [string]$Detail, [string]$Command) {
        $out.Add([pscustomobject]@{ Id = $Id; Title = (Get-Msg $Id); Status = $Status; Detail = $Detail; Command = $Command })
    }

    $gpus = @($inv['Gpus'] | Where-Object { $_ })
    if ($gpus.Count) {
        Add-Check 'gpu' 'Info' (Get-Msg 'gpuList' @(($gpus.Name) -join ', ')) $null
        foreach ($g in $gpus) {
            if (-not $g.DriverDate) { continue }
            $days = [math]::Floor(($Today - [datetime]$g.DriverDate).TotalDays)
            $d = Get-Msg 'driverAge' @($g.Name, $g.DriverVersion, $g.DriverDate, $days)
            if ($days -gt 183) { Add-Check 'gpuDriver' 'Warn' "$d $(Get-Msg 'driverOld')" $null } else { Add-Check 'gpuDriver' 'Ok' $d $null }
        }
        $vendors = @($gpus | ForEach-Object { Get-GuildaGpuVendor -Name $_.Name } | Where-Object { $_ } | Select-Object -Unique)
        foreach ($v in $vendors) {
            $app = $script:VendorApps[$v]
            if ($app.WinGetId) { Add-Check 'vendorApp' 'Info' (Get-Msg 'vendorAdvice' @($app.Name, "winget install --id $($app.WinGetId) --exact")) "winget install --id $($app.WinGetId) --exact" }
            else { Add-Check 'vendorApp' 'Info' (Get-Msg 'vendorManual' @($app.Name, $app.Url)) $null }
        }
        if ($gpus.Count -ge 2) { Add-Check 'hybrid' 'Info' (Get-Msg 'hybridAdvice') 'start ms-settings:display-advancedgraphics' }
    } else { Add-Check 'gpu' 'Info' (Get-Msg 'unknown') $null }

    $mods = @($inv['MemoryModules'] | Where-Object { $_ })
    $socketed = @($mods | Where-Object { $_.FormFactor -in 8, 12 })
    if ($mods.Count -and $socketed.Count -eq 0) { Add-Check 'memoryChannels' 'Info' (Get-Msg 'soldered' @("$(($mods | Measure-Object CapacityGB -Sum).Sum) GB")) $null }
    elseif ($socketed.Count -eq 1) { Add-Check 'memoryChannels' 'Warn' (Get-Msg 'oneModule' @($socketed[0].CapacityGB)) $null }
    elseif ($socketed.Count -ge 2) { Add-Check 'memoryChannels' 'Ok' (Get-Msg 'twoModules' @($socketed.Count)) $null }

    if ($inv['HasBattery']) {
        if ($inv['OnAc']) { Add-Check 'powerSource' 'Ok' "$(Get-Msg 'onAcGame') $(Get-Msg 'powerAdvice')" 'start ms-settings:powersleep' }
        else { Add-Check 'powerSource' 'Warn' "$(Get-Msg 'onBatteryGame') $(Get-Msg 'powerAdvice')" 'start ms-settings:powersleep' }
    }
    switch ($inv['VbsRunning']) {
        $true { Add-Check 'vbs' 'Info' (Get-Msg 'vbsOnGame') $null }
        $false { Add-Check 'vbs' 'Info' (Get-Msg 'vbsOffGame') $null }
    }
    Add-Check 'gameMode' 'Info' (Get-Msg 'gameModeAdvice') 'start ms-settings:gaming-gamemode'
    $out.ToArray()
}

Export-ModuleMember -Function Get-GuildaPerformanceText, Get-GuildaPerformanceLanguage, Get-GuildaPerformanceDataRoot, Read-GuildaJsonFile, Write-GuildaJsonFile,
    Get-GuildaHealthInventory, Get-GuildaHealthCheck, Get-GuildaBackupSummary,
    Get-GuildaStartupLocation, Get-GuildaStartupEntry, Get-GuildaStartupApproved, Set-GuildaStartupApproved, Test-GuildaIsAdmin,
    Test-GuildaStartupEnabled, ConvertTo-GuildaStartupApproved, Get-GuildaStartupItem, Get-GuildaStartupJournalPath, Set-GuildaStartupItem,
    Get-GuildaStartupChange, Undo-GuildaStartupChange,
    Invoke-GuildaPowerCfg, ConvertFrom-GuildaPowerCfgLine, Get-GuildaPowerScheme, Get-GuildaActivePowerScheme,
    Get-GuildaGameModeConfigPath, Get-GuildaGameModeConfig, Get-GuildaGameModeStatePath, Get-GuildaGameModeStatus, Get-GuildaOneDrivePath,
    Get-GuildaRunningProcess, Close-GuildaProcessPolitely, Start-GuildaExecutable, Start-GuildaGameMode, Stop-GuildaGameMode,
    Get-GuildaPresentMonPin, Get-GuildaPresentMonPath, Install-GuildaPresentMon, ConvertFrom-GuildaPresentMonCsv, Get-GuildaFrameTimeSummary,
    Compare-GuildaBenchResult, Get-GuildaBenchFolder, Measure-GuildaGamePerformance, Get-GuildaBenchResult,
    Get-GuildaGpuVendor, Get-GuildaGamingInventory, Get-GuildaGamingAdvice
