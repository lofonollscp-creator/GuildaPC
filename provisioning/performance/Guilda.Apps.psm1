# SPDX-License-Identifier: GPL-3.0-or-later
# GuildaOS app updates and the weekly check (W12, ADR-0023).
#
# App updates use Microsoft's WinGet PowerShell module (Microsoft.WinGet.Client): a list of what can be
# updated, a preview, apps you hold back, and the update itself when you ask for it. Only the winget
# community source is used; Microsoft Store apps update themselves.
#
# The weekly check is a scheduled task of the signed-in user (never elevated). It runs the health report,
# the security audit, the backup age and the list of app updates, changes nothing, and shows a
# notification only when something needs a look.

#Requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Guilda.Performance.psm1')

$script:TaskName = 'GuildaOS weekly check'

function Get-GuildaAppsConfigPath { [CmdletBinding()][OutputType([string])] param() Join-Path (Get-GuildaPerformanceDataRoot) 'apps.json' }

function Get-GuildaAppHold {
    <# The winget ids you keep at their current version. #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param()
    $c = Read-GuildaJsonFile -Path (Get-GuildaAppsConfigPath) -Default @{}
    if ($c.ContainsKey('Hold')) { @($c.Hold | Where-Object { $_ -is [string] -and $_ -match '^[A-Za-z0-9][A-Za-z0-9.+_-]{1,127}$' }) }
}

function Set-GuildaAppHold {
    <#
    .SYNOPSIS
        Keeps an app at its current version (-Held $true) or lets it update again (-Held $false).
    .EXAMPLE
        Set-GuildaAppHold -Id Mozilla.Firefox -Held $true
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9][A-Za-z0-9.+_-]{1,127}$')][string]$Id,
        [Parameter(Mandatory)][bool]$Held
    )
    $hold = [Collections.Generic.List[string]]::new([string[]]@(Get-GuildaAppHold))
    if ($Held -and $Id -notin $hold) { $hold.Add($Id) }
    if (-not $Held) { $null = $hold.RemoveAll({ param($x) $x -eq $Id }) }
    if ($PSCmdlet.ShouldProcess((Get-GuildaAppsConfigPath), $(if ($Held) { "Hold $Id" } else { "Release $Id" }))) {
        Write-GuildaJsonFile -Path (Get-GuildaAppsConfigPath) -Value @{ Hold = $hold.ToArray() }
    }
    $hold.ToArray()
}

function Test-GuildaWinGetModule {
    <# True when Microsoft.WinGet.Client is installed. #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    [bool](Get-Module -ListAvailable -Name Microsoft.WinGet.Client)
}

function Install-GuildaWinGetModule {
    <# Installs Microsoft.WinGet.Client for the current user from the PowerShell Gallery (published by Microsoft). #>
    [CmdletBinding(SupportsShouldProcess)]
    param()
    if (Test-GuildaWinGetModule) { return }
    if ($PSCmdlet.ShouldProcess('Microsoft.WinGet.Client', 'Install for the current user from the PowerShell Gallery')) {
        Install-PSResource -Name Microsoft.WinGet.Client -Scope CurrentUser -TrustRepository -Quiet
    }
}

function Get-GuildaWinGetUpgradeable {
    <# Backend: installed winget packages with an update available. Mocked in tests. #>
    [CmdletBinding()]
    param()
    if (-not (Test-GuildaWinGetModule)) { throw 'Microsoft.WinGet.Client is not installed: guilda apps setup.' }
    Import-Module Microsoft.WinGet.Client
    Get-WinGetPackage -Source winget | Where-Object { $_.IsUpdateAvailable } | ForEach-Object {
        @{ Id = [string]$_.Id; Name = [string]$_.Name; Installed = [string]$_.InstalledVersion; Available = [string]@($_.AvailableVersions)[0] }
    }
}

function Invoke-GuildaWinGetUpdate {
    <# Backend: updates one package silently; returns @{ Ok; Message }. Mocked in tests. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Id)
    Import-Module Microsoft.WinGet.Client
    $r = Update-WinGetPackage -Id $Id -Source winget -Mode Silent
    @{ Ok = ([string]$r.Status -eq 'Ok'); Message = [string]$r.Status }
}

function Get-GuildaAppUpdate {
    <# The apps that can be updated, with Held marked. #>
    [CmdletBinding()]
    [OutputType([pscustomobject[]])]
    param()
    $hold = @(Get-GuildaAppHold)
    @(Get-GuildaWinGetUpgradeable | Where-Object { $_ } | ForEach-Object {
            [pscustomobject]@{ Id = $_.Id; Name = $_.Name; Installed = $_.Installed; Available = $_.Available; Held = $_.Id -in $hold }
        } | Sort-Object Name)
}

function Update-GuildaApp {
    <#
    .SYNOPSIS
        Updates the apps you name (-Id) or all that are not held (-All). -WhatIf shows what would update.
    .NOTES
        There is no undo: winget cannot always go back to an older version. Hold an app before if you
        need to keep its version (Set-GuildaAppHold).
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject[]])]
    param(
        [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9.+_-]{1,127}$')][string[]]$Id,
        [switch]$All
    )
    if (-not $Id -and -not $All) { throw 'Name the apps (-Id) or use -All.' }
    $updates = Get-GuildaAppUpdate
    $chosen = if ($All) { @($updates | Where-Object { -not $_.Held }) } else {
        foreach ($i in $Id) {
            $u = $updates | Where-Object Id -EQ $i
            if (-not $u) { throw "'$i' has no update (guilda apps lists them)." }
            $u
        }
    }
    $out = foreach ($u in @($chosen)) {
        if (-not $PSCmdlet.ShouldProcess("$($u.Name) ($($u.Id))", "Update $($u.Installed) -> $($u.Available)")) { continue }
        $r = Invoke-GuildaWinGetUpdate -Id $u.Id
        [pscustomobject]@{ Id = $u.Id; Name = $u.Name; From = $u.Installed; To = $u.Available; Ok = [bool]$r.Ok; Message = $r.Message }
    }
    @($out)
}

# =================================================================================================
# Weekly check
# =================================================================================================

function Get-GuildaWeeklyCheckSummary {
    <#
    .SYNOPSIS
        Picks what deserves a notification from the week's checks: every Warn, plus the number of app
        updates. Pure.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [object[]]$Health = @(),
        [object[]]$Security = @(),
        [int]$AppUpdates = 0,
        [ValidateSet('es', 'en')][string]$Language = (Get-GuildaPerformanceLanguage)
    )
    $warn = @(@($Health) + @($Security) | Where-Object { $_ -and $_.Status -eq 'Warn' })
    $lines = [Collections.Generic.List[string]]::new()
    foreach ($w in $warn) { $lines.Add("$($w.Title)") }
    if ($AppUpdates -gt 0) { $lines.Add($(if ($Language -eq 'es') { "$AppUpdates app(s) con actualización: guilda apps" } else { "$AppUpdates app update(s): guilda apps" })) }
    $title = if ($Language -eq 'es') { "GuildaOS: $($lines.Count) cosa(s) que revisar" } else { "GuildaOS: $($lines.Count) thing(s) to look at" }
    $more = if ($Language -eq 'es') { 'Detalles: guilda health y guilda security' } else { 'Details: guilda health and guilda security' }
    [pscustomobject]@{
        Notify = $lines.Count -gt 0
        Title  = $title
        Body   = (@($lines | Select-Object -First 3) + $more) -join "`n"
        Items  = $lines.ToArray()
    }
}

function ConvertTo-GuildaToastXml {
    <# The toast XML (ToastGeneric template) with the text escaped. Pure. #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Title, [Parameter(Mandatory)][string]$Body)
    $e = { param($t) [Security.SecurityElement]::Escape($t) }
    $lines = ($Body -split "`n" | Select-Object -First 4 | ForEach-Object { "<text>$(& $e $_)</text>" }) -join ''
    "<toast><visual><binding template=`"ToastGeneric`"><text>$(& $e $Title)</text>$lines</binding></visual></toast>"
}

# Windows PowerShell 5.1 code that shows the toast. It runs as a command, not a script file, so it needs
# no change to the execution policy. The app id is Windows PowerShell's own, registered by Windows.
$script:ToastCommand = @'
param([string]$Path)
$null = [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
$null = [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime]
$xml = New-Object Windows.Data.Xml.Dom.XmlDocument
$xml.LoadXml([IO.File]::ReadAllText($Path))
$app = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($app).Show([Windows.UI.Notifications.ToastNotification]::new($xml))
'@

function Show-GuildaNotification {
    <#
    .SYNOPSIS
        Shows a Windows notification. PowerShell 7 cannot reach the WinRT notification API, so the toast is
        shown by Windows PowerShell 5.1, which ships with every Windows.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$Title, [Parameter(Mandatory)][string]$Body)
    $xml = ConvertTo-GuildaToastXml -Title $Title -Body $Body
    $file = Join-Path (Get-GuildaPerformanceDataRoot) 'toast.xml'
    if (-not $PSCmdlet.ShouldProcess($Title, 'Show a notification')) { return }
    $null = New-Item -ItemType Directory -Path (Split-Path -Parent $file) -Force
    Set-Content -LiteralPath $file -Value $xml -Encoding utf8
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $quoted = $file -replace "'", "''"
    & $ps -NoProfile -NonInteractive -Command "& { $script:ToastCommand } '$quoted'"
}

function Get-GuildaWeeklyTaskDefinition {
    <#
    .SYNOPSIS
        What the weekly task runs and when: Mondays at 10:00 (or at the next sign-in if the PC was off),
        as the signed-in user, not elevated, hidden. Pure, so the definition is tested.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory)][string]$ScriptPath, [string]$PwshPath = 'pwsh.exe')
    @{
        TaskName  = $script:TaskName
        Execute   = $PwshPath
        Arguments = "-NoLogo -NoProfile -NonInteractive -WindowStyle Hidden -File `"$ScriptPath`" check -Notify"
        DayOfWeek = 'Monday'
        At        = '10:00'
        RunLevel  = 'Limited'
    }
}

function Enable-GuildaWeeklyCheck {
    <# Creates (or replaces) the weekly check task for the current user. #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$ScriptPath)
    $d = Get-GuildaWeeklyTaskDefinition -ScriptPath $ScriptPath -PwshPath ((Get-Command pwsh -ErrorAction SilentlyContinue).Source ?? 'pwsh.exe')
    if (-not $PSCmdlet.ShouldProcess($d.TaskName, 'Create the weekly check task (Mondays 10:00, not elevated)')) { return }
    $action = New-ScheduledTaskAction -Execute $d.Execute -Argument $d.Arguments
    $trigger = New-ScheduledTaskTrigger -Weekly -DaysOfWeek $d.DayOfWeek -At $d.At
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 15)
    $principal = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel $d.RunLevel
    $null = Register-ScheduledTask -TaskName $d.TaskName -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force
}

function Disable-GuildaWeeklyCheck {
    <# Removes the weekly check task. #>
    [CmdletBinding(SupportsShouldProcess)]
    param()
    $t = Get-ScheduledTask -TaskName $script:TaskName -ErrorAction SilentlyContinue
    if ($t -and $PSCmdlet.ShouldProcess($script:TaskName, 'Remove the weekly check task')) { Unregister-ScheduledTask -TaskName $script:TaskName -Confirm:$false }
}

function Get-GuildaWeeklyCheckStatus {
    <# Whether the task exists, and the result of the last check. #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()
    $t = if ($IsWindows) { Get-ScheduledTask -TaskName $script:TaskName -ErrorAction SilentlyContinue } else { $null }
    $last = Read-GuildaJsonFile -Path (Join-Path (Get-GuildaPerformanceDataRoot) 'weekly-check.json') -Default $null
    [pscustomobject]@{ Enabled = [bool]$t; LastCheck = $last }
}

Export-ModuleMember -Function Get-GuildaAppsConfigPath, Get-GuildaAppHold, Set-GuildaAppHold, Test-GuildaWinGetModule, Install-GuildaWinGetModule,
    Get-GuildaWinGetUpgradeable, Invoke-GuildaWinGetUpdate, Get-GuildaAppUpdate, Update-GuildaApp,
    Get-GuildaWeeklyCheckSummary, ConvertTo-GuildaToastXml, Show-GuildaNotification, Get-GuildaWeeklyTaskDefinition,
    Enable-GuildaWeeklyCheck, Disable-GuildaWeeklyCheck, Get-GuildaWeeklyCheckStatus
