# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
    Applies a GuildaOS profile to this Windows 11 installation (phase A, ADR-0001), idempotently.
.DESCRIPTION
    1. Loads and validates the profile (profiles/<name>.psd1, with its Includes).
    2. Creates a System Restore point (best effort; see -RequireRestorePoint).
    3. Applies every setting, recording the previous state in a journal under
       %ProgramData%\GuildaOS\provision\runs\<RunId>, and verifies registry writes.
    4. Prints a summary. A second run reports no changes.

    Software profiles (W2: essentials, web, office, dev, full) install packages with winget through
    the Microsoft.WinGet.Client module, which is installed from the PowerShell Gallery if missing.
    Optional packages are skipped unless listed in -IncludeOptional ('*' = all of them).

    -WhatIf (or -Mode Test) only reports what would change. -Undo reverts a run from its journal.

    -LocalPackage applies one of your local packages (W9, ADR-0018) instead of a shipped profile: its settings,
    the shipped settings it Includes (with its Overrides replacing them by Id) and its PowerShell module, which
    is installed for all users. Packages are read from this PC's overlay (%ProgramData%\GuildaOS\overlay\packages,
    filled by GuildaPrivSvc), or from the copy an ISO carried (%ProgramData%\GuildaOS\layer\local).
.EXAMPLE
    .\provisioning\Invoke-GuildaProvision.ps1 -Profile base -WhatIf
.EXAMPLE
    .\provisioning\Invoke-GuildaProvision.ps1 -Profile base
.EXAMPLE
    .\provisioning\Invoke-GuildaProvision.ps1 -Profile full -IncludeOptional office.libreoffice, dev.vs-buildtools
.EXAMPLE
    .\provisioning\Invoke-GuildaProvision.ps1 -Profile pentest -AcceptLegalNotice   # after reading the notice
.EXAMPLE
    .\provisioning\Invoke-GuildaProvision.ps1 -LocalPackage Guilda.Local.MyTools -WhatIf
.EXAMPLE
    .\provisioning\Invoke-GuildaProvision.ps1 -Undo            # undo the latest run
.EXAMPLE
    .\provisioning\Invoke-GuildaProvision.ps1 -ListRuns
#>
#Requires -Version 7.4
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Undo', Justification = 'Selects the parameter set.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'ListRuns', Justification = 'Selects the parameter set.')]
[CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'Apply')]
param(
    [Parameter(ParameterSetName = 'Apply', Position = 0)]
    [Alias('Profile')]
    [ValidatePattern('^[a-z0-9][a-z0-9-]{0,31}$')][string]$ProfileName = 'base',

    [Parameter(ParameterSetName = 'Apply')]
    [ValidatePattern('^Guilda\.Local\.[A-Z][A-Za-z0-9]{1,39}$')][string]$LocalPackage,

    # Where local packages are looked for; by default the overlay, then the ISO's copy.
    [Parameter(ParameterSetName = 'Apply')][string[]]$LocalRoot,

    [Parameter(ParameterSetName = 'Apply')]
    [ValidateSet('Apply', 'Test')][string]$Mode = 'Apply',

    [Parameter(ParameterSetName = 'Apply')]
    [ValidateSet('CurrentUser', 'DefaultUser')][string[]]$UserTarget = @('CurrentUser', 'DefaultUser'),

    [Parameter(ParameterSetName = 'Apply')]
    [ValidatePattern('^(\*|[a-z0-9][a-z0-9.-]{1,79})$')][string[]]$IncludeOptional = @(),

    # Profiles with a legal notice (pentest) are applied only after it is accepted; previews just show it.
    [Parameter(ParameterSetName = 'Apply')][switch]$AcceptLegalNotice,

    [Parameter(ParameterSetName = 'Apply')][switch]$NoRestorePoint,
    [Parameter(ParameterSetName = 'Apply')][switch]$RequireRestorePoint,

    [Parameter(ParameterSetName = 'Undo', Mandatory)][switch]$Undo,
    [Parameter(ParameterSetName = 'Undo')][string]$RunId,

    [Parameter(ParameterSetName = 'List', Mandatory)][switch]$ListRuns,

    [string]$StateRoot,
    [switch]$PassThru
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$provisioningRoot = $PSScriptRoot
Import-Module (Join-Path $provisioningRoot 'modules/Guilda.Provision/Guilda.Provision.psm1') -Force
Import-Module (Join-Path $provisioningRoot '../tools/common/Guilda.Common.psm1') -Force

if (-not $IsWindows) { throw 'GuildaOS provisioning runs on Windows 11 only.' }
$guildaData = Join-Path $env:ProgramData 'GuildaOS'
if (-not $StateRoot) { $StateRoot = Join-Path $guildaData 'provision' }

function Initialize-GuildaWinGet {
    <# Makes sure winget and the Microsoft.WinGet.Client module are usable (software profiles only). #>
    [CmdletBinding(SupportsShouldProcess)]
    param()
    if (-not (Get-Module -ListAvailable -Name Microsoft.WinGet.Client)) {
        if (-not $PSCmdlet.ShouldProcess('Microsoft.WinGet.Client (PowerShell Gallery, all users)', 'Install module')) {
            throw 'The Microsoft.WinGet.Client module is required to preview software profiles: Install-PSResource Microsoft.WinGet.Client -Scope AllUsers'
        }
        Write-GuildaLog -Component provision -Message 'Installing the Microsoft.WinGet.Client module from the PowerShell Gallery.'
        Install-PSResource -Name Microsoft.WinGet.Client -Scope AllUsers -TrustRepository -Quiet
    }
    Import-Module Microsoft.WinGet.Client -ErrorAction Stop
    try { Assert-WinGetPackageManager -ErrorAction Stop } catch {
        if (-not $PSCmdlet.ShouldProcess('WinGet (App Installer)', 'Repair-WinGetPackageManager -AllUsers -Latest')) {
            throw "winget is not ready: $($_.Exception.Message). Run Repair-WinGetPackageManager -AllUsers -Latest as administrator."
        }
        Write-GuildaLog -Component provision -Message 'Repairing the WinGet package manager (App Installer).'
        Repair-WinGetPackageManager -AllUsers -Latest
    }
}

function Write-Summary {
    param([object[]]$Results)
    $Results | Sort-Object Action, Id | Format-Table -AutoSize Action, Id, Target, Message | Out-String -Width 220 | Write-Host
    $groups = $Results | Group-Object Action | ForEach-Object { "$($_.Name): $($_.Count)" }
    Write-Host ("Summary -> " + ($groups -join ' | '))
}

switch ($PSCmdlet.ParameterSetName) {
    'List' {
        Get-GuildaProvisionRun -StateRoot $StateRoot |
            Select-Object runId, profile, profileVersion, edition, @{ n = 'changes'; e = { @($_.entries).Count } }, undone, finishedUtc |
            Format-Table -AutoSize
        return
    }

    'Undo' {
        if (-not (Test-GuildaIsAdministrator)) { throw 'Undo needs an elevated PowerShell 7 session.' }
        if (-not $RunId) {
            $latest = Get-GuildaProvisionRun -StateRoot $StateRoot | Where-Object { -not $_.undone } | Select-Object -First 1
            if (-not $latest) { throw 'There is no run left to undo.' }
            $RunId = $latest.runId
        }
        $run = Get-GuildaProvisionRun -StateRoot $StateRoot -RunId $RunId
        if ($run -and @($run.entries | Where-Object Type -EQ 'WinGetPackage').Count -gt 0) { Initialize-GuildaWinGet }
        $results = Undo-GuildaProvisionRun -StateRoot $StateRoot -RunId $RunId
        if ($results) {
            $results | Format-Table -AutoSize Action, Id, Target, Message | Out-String -Width 220 | Write-Host
            Write-Host 'Sign out and back in (or restart) so that every reverted setting takes effect.'
        }
        if ($PassThru) { $results }
        return
    }

    'Apply' {
        if ($WhatIfPreference) { $Mode = 'Test' }
        $isAdmin = Test-GuildaIsAdministrator
        if ($Mode -eq 'Apply' -and -not $isAdmin) { throw 'Applying a profile needs an elevated PowerShell 7 session (use -WhatIf to preview without elevation).' }
        if (-not $isAdmin -and 'DefaultUser' -in $UserTarget) {
            Write-Warning 'Not elevated: the Default user profile cannot be inspected; previewing the current user only.'
            $UserTarget = @($UserTarget | Where-Object { $_ -ne 'DefaultUser' })
        }

        if ($LocalPackage) {
            if ($PSBoundParameters.ContainsKey('ProfileName')) { throw 'Give either -Profile or -LocalPackage, not both.' }
            Import-Module (Join-Path $provisioningRoot 'local/Guilda.LocalPackage.psm1') -Force
            if (-not $LocalRoot) { $LocalRoot = @((Join-Path $guildaData 'overlay\packages'), (Join-Path $guildaData 'layer\local')) }
            $root = $LocalRoot | Where-Object { Test-Path -LiteralPath (Join-Path $_ $LocalPackage) -PathType Container } | Select-Object -First 1
            if (-not $root) { throw "Local package $LocalPackage is not in $($LocalRoot -join ' or '). Put it in the overlay first: guilda local apply $LocalPackage" }
            $definition = Get-GuildaLocalPackage -Name $LocalPackage -LocalRoot $root -ProfilesRoot (Join-Path $provisioningRoot 'profiles') -Analyzer IfAvailable
            foreach ($o in $definition.OverrideDiff) {
                # Never merged: the local setting wins, and the shipped one is shown so an update's change is seen.
                Write-Host "Override $($o.Id): shipped $($o.Shipped)" -ForegroundColor DarkYellow
                Write-Host "           local   $($o.Local)" -ForegroundColor DarkYellow
            }
        } else {
            $definition = Get-GuildaProfile -Name $ProfileName -ProfilesRoot (Join-Path $provisioningRoot 'profiles')
        }
        foreach ($notice in $definition.LegalNotices) {
            Write-Host ''
            Write-Host $notice -ForegroundColor Yellow
            Write-Host ''
        }
        if (@($definition.LegalNotices).Count -gt 0 -and $Mode -eq 'Apply' -and -not $WhatIfPreference) {
            if (-not $AcceptLegalNotice) { throw "Profile '$($definition.Name)' has a legal notice (above). Read it, then run again with -AcceptLegalNotice." }
            Write-GuildaLog -Component provision -Message "Legal notice accepted for profile '$($definition.Name)'" -Data @{ user = [Environment]::UserName }
        }
        $edition = Get-GuildaWindowsEdition
        Write-Host "GuildaOS provisioning: profile '$($definition.Name)' v$($definition.Version) on Windows $edition ($Mode), $(@($definition.Settings).Count) settings."
        if (@($definition.Settings | Where-Object Type -EQ 'WinGetPackage').Count -gt 0) {
            # In preview (-WhatIf) nothing is installed: ShouldProcess refuses and a clear error is shown.
            Initialize-GuildaWinGet -WhatIf:($Mode -eq 'Test')
        }

        if ($Mode -eq 'Apply') {
            # Preview first: no restore point or journal when nothing would change (idempotent re-runs).
            $preview = Invoke-GuildaProfile -Definition $definition -Mode Test -UserTargets $UserTarget -StateRoot $StateRoot `
                -ProvisioningRoot $provisioningRoot -GuildaData $guildaData -Edition $edition -IncludeOptional $IncludeOptional
            if (-not ($preview | Where-Object Action -EQ 'WouldChange')) {
                Write-Summary -Results $preview
                Write-Host 'Nothing to change: the system already matches the profile.'
                if ($PassThru) { $preview }
                return
            }
            if (-not $NoRestorePoint) {
                $ok = $false
                try { $ok = New-GuildaRestorePoint -Description "GuildaOS: before profile $($definition.Name)" } catch {
                    Write-Warning "Restore point failed: $($_.Exception.Message)"
                }
                if (-not $ok) {
                    $msg = 'No restore point was created (System Protection off, or one already exists from the last 24 h). The run journal still allows undo.'
                    if ($RequireRestorePoint) { throw $msg }
                    Write-Warning $msg
                }
            }
        }

        $results = Invoke-GuildaProfile -Definition $definition -Mode $Mode -UserTargets $UserTarget -StateRoot $StateRoot `
            -ProvisioningRoot $provisioningRoot -GuildaData $guildaData -Edition $edition -IncludeOptional $IncludeOptional
        Write-Summary -Results $results

        $changed = @($results | Where-Object Action -EQ 'Changed')
        if ($changed | Where-Object { $_.Id -eq 'branding.wallpaper' -and $_.Target -like 'HKCU*' }) {
            try { Update-GuildaDesktopWallpaper -Path (Join-Path $guildaData 'branding\wallpaper.jpg') } catch { Write-Warning "Could not refresh the wallpaper now: $($_.Exception.Message)" }
        }
        if ($changed) {
            $run = Get-GuildaProvisionRun -StateRoot $StateRoot | Select-Object -First 1
            Write-Host "Run $($run.runId) recorded. Undo with: .\provisioning\Invoke-GuildaProvision.ps1 -Undo -RunId $($run.runId)"
            Write-Host 'Sign out and back in (or restart) so that every setting takes effect.'
        }
        if ($PassThru) { $results }
        if ($results | Where-Object Action -EQ 'Failed') { exit 1 }
    }
}
