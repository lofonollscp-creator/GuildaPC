# SPDX-License-Identifier: GPL-3.0-or-later
# GuildaOS report for several PCs (W12, ADR-0023). Each PC writes one JSON file (guilda report) into a folder
# you choose, for example a shared folder of the office. 'guilda fleet' reads that folder and writes one
# self-contained HTML page: no server, no cloud, no scripts in the page.
#
# Reports come from other PCs, so the page treats them as untrusted: only known fields are read, every
# value is HTML-encoded, and the page's Content-Security-Policy allows no scripts and no remote content.

#Requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Guilda.Performance.psm1')

$script:MaxReportBytes = 1MB

function Get-GuildaPcInventory {
    <# Basic facts about this PC for the report. Read-only. #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()
    function Read-Probe([scriptblock]$Probe) { try { & $Probe } catch { $null } }
    $os = Read-Probe { Get-CimInstance -ClassName Win32_OperatingSystem }
    $cs = Read-Probe { Get-CimInstance -ClassName Win32_ComputerSystem }
    $cpu = Read-Probe { Get-CimInstance -ClassName Win32_Processor | Select-Object -First 1 }
    $display = Read-Probe { (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -Name DisplayVersion).DisplayVersion }
    $versionFile = Join-Path $PSScriptRoot '../../VERSION'
    @{
        Computer  = [Environment]::MachineName
        User      = [Environment]::UserName
        Os        = if ($os) { "$($os.Caption) $display (build $($os.BuildNumber))" } else { $null }
        Model     = if ($cs) { "$($cs.Manufacturer) $($cs.Model)".Trim() } else { $null }
        Cpu       = if ($cpu) { ([string]$cpu.Name).Trim() } else { $null }
        MemoryGB  = if ($cs) { [math]::Round($cs.TotalPhysicalMemory / 1GB, 1) } else { $null }
        GuildaOS  = if (Test-Path -LiteralPath $versionFile) { (Get-Content -LiteralPath $versionFile -Raw).Trim() } else { $null }
    }
}

function New-GuildaPcReport {
    <#
    .SYNOPSIS
        Builds this PC's report (inventory, health, security, backup, app updates) and writes it as
        <computer>.json into -OutDirectory (default %LOCALAPPDATA%\GuildaOS\reports).
    .EXAMPLE
        New-GuildaPcReport -OutDirectory \\servidor\informes
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [string]$OutDirectory = (Join-Path (Get-GuildaPerformanceDataRoot) 'reports'),
        [hashtable]$Inventory,
        [object[]]$Health,
        [object[]]$Security,
        [hashtable]$Backup,
        [Nullable[int]]$AppUpdates,
        [ValidateSet('es', 'en')][string]$Language = (Get-GuildaPerformanceLanguage)
    )
    if (-not $Inventory) { $Inventory = Get-GuildaPcInventory }
    $pick = { param($c) @($c | Where-Object { $_ } | ForEach-Object { [ordered]@{ Id = [string]$_.Id; Title = [string]$_.Title; Status = [string]$_.Status; Detail = [string]$_.Detail } }) }
    $report = [ordered]@{
        Format     = 'guildaos.pc-report/1'
        Language   = $Language
        At         = (Get-Date).ToUniversalTime().ToString('o')
        Pc         = $Inventory
        Health     = & $pick $Health
        Security   = & $pick $Security
        Backup     = $Backup
        AppUpdates = $AppUpdates
    }
    $name = ([string]$Inventory.Computer -replace '[^A-Za-z0-9._-]', '_')
    if (-not $name) { $name = 'pc' }
    $file = Join-Path $OutDirectory "$name.json"
    if ($PSCmdlet.ShouldProcess($file, 'Write the PC report')) { Write-GuildaJsonFile -Path $file -Value $report }
    [pscustomobject]@{ Path = $file; Report = $report }
}

function Read-GuildaPcReport {
    <#
    .SYNOPSIS
        Reads every *.json report in a folder. Files that are too big, not JSON or not a GuildaOS report are
        listed in Skipped, not read.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Folder)
    if (-not (Test-Path -LiteralPath $Folder -PathType Container)) { throw "Folder '$Folder' not found." }
    $reports = [Collections.Generic.List[hashtable]]::new()
    $skipped = [Collections.Generic.List[string]]::new()
    foreach ($f in Get-ChildItem -LiteralPath $Folder -Filter '*.json' -File) {
        if ($f.Length -gt $script:MaxReportBytes) { $skipped.Add("$($f.Name): too big"); continue }
        try { $r = Get-Content -LiteralPath $f.FullName -Raw | ConvertFrom-Json -AsHashtable -Depth 10 } catch { $skipped.Add("$($f.Name): not JSON"); continue }
        if ($r -isnot [hashtable] -or $r['Format'] -ne 'guildaos.pc-report/1') { $skipped.Add("$($f.Name): not a GuildaOS report"); continue }
        $reports.Add($r)
    }
    [pscustomobject]@{ Reports = $reports.ToArray(); Skipped = $skipped.ToArray() }
}

function ConvertTo-GuildaFleetHtml {
    <#
    .SYNOPSIS
        One HTML page for many PC reports. Pure. Every value is encoded; the page has no scripts.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][hashtable[]]$Reports,
        [string[]]$Skipped = @(),
        [datetime]$Now = (Get-Date),
        [ValidateSet('es', 'en')][string]$Language = (Get-GuildaPerformanceLanguage)
    )
    $es = $Language -eq 'es'
    $h = { param($v) [Net.WebUtility]::HtmlEncode([string]$v) }
    function Get-Field($Table, [string]$Name) { if ($Table -is [System.Collections.IDictionary] -and $Table.Contains($Name)) { $Table[$Name] } else { $null } }
    function Get-CheckList($Report, [string]$Name) { @((Get-Field $Report $Name) | Where-Object { $_ -is [System.Collections.IDictionary] }) }
    $statusClass = @{ Ok = 'ok'; Info = 'info'; Warn = 'warn' }

    $rows = [Text.StringBuilder]::new()
    $details = [Text.StringBuilder]::new()
    $sorted = @($Reports | Sort-Object { [string](Get-Field (Get-Field $_ 'Pc') 'Computer') })
    foreach ($r in $sorted) {
        $pc = Get-Field $r 'Pc'
        $checks = @(Get-CheckList $r 'Health') + @(Get-CheckList $r 'Security')
        $warn = @($checks | Where-Object { (Get-Field $_ 'Status') -eq 'Warn' })
        $at = try { [datetime](Get-Field $r 'At') } catch { $null }
        $age = if ($at) { [math]::Floor(($Now.ToUniversalTime() - $at.ToUniversalTime()).TotalDays) } else { $null }
        $ageText = if ($null -eq $age) { '?' } elseif ($es) { "hace $age d" } else { "$age d ago" }
        $find = { param($id) $c = $checks | Where-Object { (Get-Field $_ 'Id') -eq $id } | Select-Object -First 1; if ($c) { Get-Field $c 'Status' } else { '' } }
        $cell = { param($s) if ($s) { "<td class=`"$($statusClass[[string]$s] ?? 'info')`">$(& $h $s)</td>" } else { '<td>-</td>' } }
        $updates = Get-Field $r 'AppUpdates'
        $null = $rows.Append('<tr>').
            Append("<td><a href=`"#pc-$([array]::IndexOf($sorted, $r))`">$(& $h (Get-Field $pc 'Computer'))</a></td>").
            Append("<td>$(& $h $ageText)</td>").
            Append("<td class=`"$(if ($warn.Count) { 'warn' } else { 'ok' })`">$($warn.Count)</td>").
            Append((& $cell (& $find 'defender'))).Append((& $cell (& $find 'bitlocker'))).Append((& $cell (& $find 'firewall'))).
            Append((& $cell (& $find 'updates'))).Append((& $cell (& $find 'backup'))).
            Append("<td>$(if ($null -ne $updates) { & $h $updates } else { '-' })</td>").
            Append('</tr>')
        $null = $details.Append("<section id=`"pc-$([array]::IndexOf($sorted, $r))`"><h2>$(& $h (Get-Field $pc 'Computer'))</h2><p>").
            Append(((@('User', 'Os', 'Model', 'Cpu', 'MemoryGB', 'GuildaOS') | ForEach-Object { $v = Get-Field $pc $_; if ($null -ne $v -and "$v") { "<b>$(& $h $_)</b> $(& $h $v)" } }) -join ' · ')).
            Append('</p><table><tr><th></th><th></th><th></th></tr>')
        foreach ($c in $checks) {
            $s = [string](Get-Field $c 'Status')
            $null = $details.Append("<tr><td class=`"$($statusClass[$s] ?? 'info')`">$(& $h $s)</td><td>$(& $h (Get-Field $c 'Title'))</td><td>$(& $h (Get-Field $c 'Detail'))</td></tr>")
        }
        $null = $details.Append('</table></section>')
    }
    $title = if ($es) { 'GuildaOS: estado de los PCs' } else { 'GuildaOS: PC status' }
    $head = if ($es) { @('PC', 'Informe', 'Avisos', 'Antivirus', 'BitLocker', 'Firewall', 'Actualizaciones', 'Copia', 'Apps por actualizar') } else { @('PC', 'Report', 'Warnings', 'Antivirus', 'BitLocker', 'Firewall', 'Updates', 'Backup', 'App updates') }
    $skippedHtml = if ($Skipped.Count) { "<p class=`"warn`">$(if ($es) { 'No leídos' } else { 'Not read' }): $(($Skipped | ForEach-Object { & $h $_ }) -join '; ')</p>" } else { '' }
    $generated = if ($es) { "Generado el $($Now.ToString('yyyy-MM-dd HH:mm')) con $($sorted.Count) PC(s)." } else { "Generated $($Now.ToString('yyyy-MM-dd HH:mm')) from $($sorted.Count) PC(s)." }
    @"
<!DOCTYPE html>
<html lang="$Language"><head><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>$(& $h $title)</title>
<style>
body{font-family:Segoe UI,system-ui,sans-serif;margin:2rem;color:#1b1b1b;background:#fafafa}
table{border-collapse:collapse;margin:1rem 0;background:#fff}td,th{border:1px solid #ddd;padding:.35rem .6rem;text-align:left;vertical-align:top}
th{background:#f0f0f0}.ok{background:#e6f4ea}.info{background:#e8f0fe}.warn{background:#fdecea;font-weight:600}
section{margin-top:2rem}h2{margin-bottom:.2rem}p{margin:.3rem 0}
@media (prefers-color-scheme:dark){body{background:#1e1e1e;color:#eee}table{background:#262626}th{background:#333}td,th{border-color:#444}.ok{background:#1e3a26}.info{background:#1e2a44}.warn{background:#4a1f1f}a{color:#8ab4f8}}
</style></head><body>
<h1>$(& $h $title)</h1><p>$(& $h $generated)</p>$skippedHtml
<table><tr>$(($head | ForEach-Object { "<th>$(& $h $_)</th>" }) -join '')</tr>$($rows.ToString())</table>
$($details.ToString())
</body></html>
"@
}

function New-GuildaFleetReport {
    <#
    .SYNOPSIS
        Reads the reports in -Folder and writes the HTML page (default: fleet.html in that folder).
    .EXAMPLE
        New-GuildaFleetReport -Folder \\servidor\informes
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$Folder,
        [string]$OutFile,
        [ValidateSet('es', 'en')][string]$Language = (Get-GuildaPerformanceLanguage)
    )
    $read = Read-GuildaPcReport -Folder $Folder
    if (-not $OutFile) { $OutFile = Join-Path $Folder 'fleet.html' }
    $html = ConvertTo-GuildaFleetHtml -Reports $read.Reports -Skipped $read.Skipped -Language $Language
    if ($PSCmdlet.ShouldProcess($OutFile, "Write the page for $($read.Reports.Count) PC(s)")) {
        Set-Content -LiteralPath $OutFile -Value $html -Encoding utf8
    }
    [pscustomobject]@{ Path = $OutFile; Pcs = $read.Reports.Count; Skipped = $read.Skipped }
}

Export-ModuleMember -Function Get-GuildaPcInventory, New-GuildaPcReport, Read-GuildaPcReport, ConvertTo-GuildaFleetHtml, New-GuildaFleetReport
