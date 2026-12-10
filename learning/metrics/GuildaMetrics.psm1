# SPDX-License-Identifier: GPL-3.0-or-later
# Measurable experiments (spec section 16.5): capture system metrics before/after each change and
# compare them. Runs inside the Windows guest (or PC). Each probe is isolated: a failing probe
# yields $null and a note instead of aborting the measurement.

#Requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:SchemaVersion = 1

# --- probes (private, individually mockable) -----------------------------------------------------

function Get-GuildaProbeOperatingSystem {
    $os = Get-CimInstance -ClassName Win32_OperatingSystem
    [pscustomobject]@{
        caption        = $os.Caption
        version        = $os.Version
        build          = $os.BuildNumber
        lastBootUtc    = ([datetime]$os.LastBootUpTime).ToUniversalTime().ToString('o')
        totalMemoryMB  = [math]::Round($os.TotalVisibleMemorySize / 1KB, 0)
        usedMemoryMB   = [math]::Round(($os.TotalVisibleMemorySize - $os.FreePhysicalMemory) / 1KB, 0)
    }
}

function Get-GuildaProbeProcessCount { @(Get-Process).Count }

function Get-GuildaProbeServiceSummary {
    $all = @(Get-Service)
    [pscustomobject]@{
        total     = $all.Count
        running   = @($all | Where-Object Status -EQ 'Running').Count
        automatic = @($all | Where-Object StartType -EQ 'Automatic').Count
    }
}

function Get-GuildaProbeScheduledTaskSummary {
    $all = @(Get-ScheduledTask)
    [pscustomobject]@{
        total   = $all.Count
        enabled = @($all | Where-Object { $_.State -ne 'Disabled' }).Count
    }
}

function Get-GuildaProbeAppxSummary {
    [pscustomobject]@{
        installedAllUsers = @(Get-AppxPackage -AllUsers).Count
        provisioned       = @(Get-AppxProvisionedPackage -Online).Count
    }
}

function Get-GuildaProbeSystemDrive {
    $drive = Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DeviceID='$($env:SystemDrive)'"
    [pscustomobject]@{
        sizeGB = [math]::Round($drive.Size / 1GB, 2)
        usedGB = [math]::Round(($drive.Size - $drive.FreeSpace) / 1GB, 2)
    }
}

function Get-GuildaProbeBoot {
    # Event 100 = boot performance; BootTime is in milliseconds. Needs elevation.
    $evt = Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-Diagnostics-Performance/Operational'; Id = 100 } -MaxEvents 1
    $xml = [xml]$evt.ToXml()
    $data = @{}
    foreach ($d in $xml.Event.EventData.Data) { $data[$d.Name] = $d.'#text' }
    [pscustomobject]@{
        bootTimeMs     = [int]$data['BootTime']
        mainPathBootMs = [int]$data['MainPathBootTime']
        postBootMs     = [int]$data['BootPostBootTime']
        eventTimeUtc   = $evt.TimeCreated.ToUniversalTime().ToString('o')
    }
}

function Invoke-GuildaProbe {
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][scriptblock]$Probe, [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$Notes)
    try { & $Probe } catch {
        $Notes.Add("$Name unavailable: $($_.Exception.Message)")
        $null
    }
}

# --- public API ----------------------------------------------------------------------------------

function Get-GuildaMetricSnapshot {
    <#
    .SYNOPSIS
        Captures a metrics snapshot: RAM in use, processes, services, scheduled tasks, Appx packages,
        system drive usage and the last boot duration.
    .PARAMETER Label
        Short label for the experiment step (e.g. w0-clean, w1-base-profile).
    .PARAMETER SettleSeconds
        Wait before measuring so that post-boot activity calms down ("idle" RAM). Default 0;
        for comparable numbers use the same value every time (300 is recommended after a reboot).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidatePattern('^[a-z0-9][a-z0-9._-]{0,63}$')][string]$Label,
        [ValidateRange(0, 3600)][int]$SettleSeconds = 0
    )

    if ($SettleSeconds -gt 0) {
        Write-Information "Waiting $SettleSeconds s for the system to settle..." -InformationAction Continue
        Start-Sleep -Seconds $SettleSeconds
    }

    $notes = [System.Collections.Generic.List[string]]::new()
    [pscustomobject][ordered]@{
        schemaVersion  = $script:SchemaVersion
        label          = $Label
        capturedUtc    = (Get-Date).ToUniversalTime().ToString('o')
        computer       = [Environment]::MachineName
        settleSeconds  = $SettleSeconds
        os             = Invoke-GuildaProbe -Name 'os' -Notes $notes -Probe { Get-GuildaProbeOperatingSystem }
        processes      = Invoke-GuildaProbe -Name 'processes' -Notes $notes -Probe { Get-GuildaProbeProcessCount }
        services       = Invoke-GuildaProbe -Name 'services' -Notes $notes -Probe { Get-GuildaProbeServiceSummary }
        scheduledTasks = Invoke-GuildaProbe -Name 'scheduledTasks' -Notes $notes -Probe { Get-GuildaProbeScheduledTaskSummary }
        appx           = Invoke-GuildaProbe -Name 'appx' -Notes $notes -Probe { Get-GuildaProbeAppxSummary }
        systemDrive    = Invoke-GuildaProbe -Name 'systemDrive' -Notes $notes -Probe { Get-GuildaProbeSystemDrive }
        boot           = Invoke-GuildaProbe -Name 'boot' -Notes $notes -Probe { Get-GuildaProbeBoot }
        notes          = @($notes)
    }
}

function Get-GuildaNestedValue {
    param($InputObject, [Parameter(Mandatory)][string]$Path)
    $current = $InputObject
    foreach ($part in $Path.Split('.')) {
        if ($null -eq $current) { return $null }
        if ($current -is [System.Collections.IDictionary]) {
            $current = if ($current.Contains($part)) { $current[$part] } else { $null }
        } elseif ($current.PSObject.Properties.Name -contains $part) {
            $current = $current.$part
        } else { return $null }
    }
    $current
}

$script:FlatMetricMap = [ordered]@{
    'RAM in use (MB)'            = 'os.usedMemoryMB'
    'Processes'                  = 'processes'
    'Services (total)'           = 'services.total'
    'Services (running)'         = 'services.running'
    'Services (automatic)'       = 'services.automatic'
    'Scheduled tasks (total)'    = 'scheduledTasks.total'
    'Scheduled tasks (enabled)'  = 'scheduledTasks.enabled'
    'Appx installed (all users)' = 'appx.installedAllUsers'
    'Appx provisioned'           = 'appx.provisioned'
    'System drive used (GB)'     = 'systemDrive.usedGB'
    'Boot time (ms)'             = 'boot.bootTimeMs'
}

function ConvertTo-GuildaFlatMetric {
    param([Parameter(Mandatory)]$Snapshot)
    $flat = [ordered]@{}
    foreach ($k in $script:FlatMetricMap.Keys) {
        $flat[$k] = Get-GuildaNestedValue -InputObject $Snapshot -Path $script:FlatMetricMap[$k]
    }
    $flat
}

function Compare-GuildaMetricSnapshot {
    <#
    .SYNOPSIS
        Compares two metrics snapshots (objects or JSON file paths) and returns one row per metric
        with Before, After, Delta and DeltaPercent.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Before, [Parameter(Mandatory)]$After)

    $load = {
        param($x)
        if ($x -is [string]) { Get-Content -LiteralPath $x -Raw | ConvertFrom-Json } else { $x }
    }
    $b = & $load $Before
    $a = & $load $After
    foreach ($s in @($b, $a)) {
        if ($s.schemaVersion -ne $script:SchemaVersion) { throw "Unsupported metrics schemaVersion '$($s.schemaVersion)'." }
    }
    $fb = ConvertTo-GuildaFlatMetric -Snapshot $b
    $fa = ConvertTo-GuildaFlatMetric -Snapshot $a
    foreach ($k in $fb.Keys) {
        $vb = $fb[$k]; $va = $fa[$k]
        $delta = if ($null -ne $vb -and $null -ne $va) { [math]::Round([double]$va - [double]$vb, 2) } else { $null }
        $pct = if ($null -ne $delta -and [double]$vb -ne 0) { [math]::Round(100 * $delta / [double]$vb, 1) } else { $null }
        [pscustomobject]@{ Metric = $k; Before = $vb; After = $va; Delta = $delta; DeltaPercent = $pct }
    }
}

Export-ModuleMember -Function Get-GuildaMetricSnapshot, Compare-GuildaMetricSnapshot
