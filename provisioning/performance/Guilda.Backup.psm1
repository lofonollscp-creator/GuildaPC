# SPDX-License-Identifier: GPL-3.0-or-later
# GuildaOS backup (W12, ADR-0023): copies the user's folders (Documents, Desktop, Pictures...) to an external
# drive or a network folder with robocopy, checks the copy, and restores it.
#
# Rules: the backup never deletes anything at the destination (no /MIR, no /PURGE), so a file deleted by
# mistake on the PC is still in the backup. A restore never overwrites a file: by default it goes to a new
# folder, and into an existing folder it only adds missing files. No passwords are stored: a network folder
# must already be reachable by the user (File Explorer asks for its password, Windows keeps it).

#Requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Guilda.Performance.psm1')

# Known folders (Environment.SpecialFolder) backed up by default. Downloads has no SpecialFolder and is
# usually re-downloadable, so it is opt-in by path.
$script:DefaultFolders = @('MyDocuments', 'Desktop', 'MyPictures', 'MyVideos', 'MyMusic')

function Get-GuildaBackupConfigPath { [CmdletBinding()][OutputType([string])] param() Join-Path (Get-GuildaPerformanceDataRoot) 'backup.json' }
function Get-GuildaBackupStatePath { [CmdletBinding()][OutputType([string])] param() Join-Path (Get-GuildaPerformanceDataRoot) 'backup-state.json' }

function Resolve-GuildaBackupFolder {
    <# A folder entry (a SpecialFolder name or a full path) as @{ Name; Path }. #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory)][string]$Folder)
    $special = [Enum]::GetNames([Environment+SpecialFolder])
    if ($Folder -in $special) {
        $path = [Environment]::GetFolderPath([Environment+SpecialFolder]$Folder)
        $name = $Folder -replace '^My', ''
    } else {
        $path = $Folder
        $name = Split-Path -Leaf $Folder.TrimEnd('\', '/')
    }
    @{ Name = $name; Path = $path }
}

function Test-GuildaPathInside {
    <# True when Child is Parent or inside it (case-insensitive, separators normalised). #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Child, [Parameter(Mandatory)][string]$Parent)
    $norm = { param($p) ([IO.Path]::GetFullPath($p) -replace '[\\/]+', '/').TrimEnd('/') + '/' }
    (& $norm $Child).StartsWith((& $norm $Parent), [StringComparison]::OrdinalIgnoreCase)
}

function Get-GuildaBackupConfig {
    <# The backup settings: Destination, Folders. Defaults when nothing is configured yet. #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()
    $c = @{ Destination = $null; Folders = $script:DefaultFolders }
    $file = Read-GuildaJsonFile -Path (Get-GuildaBackupConfigPath) -Default @{}
    if ($file.ContainsKey('Destination') -and $file.Destination -is [string]) { $c.Destination = $file.Destination }
    if ($file.ContainsKey('Folders')) { $c.Folders = @($file.Folders | Where-Object { $_ -is [string] -and $_ }) }
    $c
}

function Set-GuildaBackupConfig {
    <#
    .SYNOPSIS
        Chooses where backups go (an external drive or a network folder) and, optionally, which folders.
    .EXAMPLE
        Set-GuildaBackupConfig -Destination E:\
    .EXAMPLE
        Set-GuildaBackupConfig -Destination \\nas\copias -Folders MyDocuments, Desktop, 'D:\Clientes'
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)][string]$Destination,
        [string[]]$Folders
    )
    if (-not (Test-Path -LiteralPath $Destination -PathType Container)) { throw "The destination '$Destination' is not reachable. Plug in the drive, or open the network folder once in File Explorer." }
    $c = Get-GuildaBackupConfig
    $c.Destination = $Destination
    if ($Folders) { $c.Folders = @($Folders) }
    foreach ($f in $c.Folders) {
        $src = (Resolve-GuildaBackupFolder $f).Path
        if (-not $src) { continue }
        if ((Test-GuildaPathInside -Child $Destination -Parent $src) -or (Test-GuildaPathInside -Child $src -Parent $Destination)) {
            throw "The destination and '$src' contain each other: choose a destination outside the folders to back up."
        }
    }
    if ($PSCmdlet.ShouldProcess((Get-GuildaBackupConfigPath), "Back up to $Destination")) {
        Write-GuildaJsonFile -Path (Get-GuildaBackupConfigPath) -Value $c
    }
    $c
}

function Get-GuildaBackupTarget {
    <# Where one folder is copied: <destination>\GuildaBackup\<computer>\<user>\<name>. #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Destination, [Parameter(Mandatory)][string]$Name)
    $computer = [Environment]::MachineName -replace '[^A-Za-z0-9._-]', '_'
    $user = [Environment]::UserName -replace '[^A-Za-z0-9._-]', '_'
    Join-Path $Destination (Join-Path 'GuildaBackup' (Join-Path $computer (Join-Path $user $Name)))
}

function Invoke-GuildaRobocopy {
    <# Runs robocopy and returns its exit code (0-7 success, 8 or more failure). Backend, mocked in tests. #>
    [CmdletBinding()]
    [OutputType([int])]
    param([Parameter(Mandatory)][string[]]$Argument)
    & robocopy.exe @Argument | Out-Null
    $LASTEXITCODE
}

function Get-GuildaRobocopyArgument {
    <#
    .SYNOPSIS
        The robocopy arguments for a backup or a restore. Pure.
    .NOTES
        /E copies subfolders; there is no /MIR or /PURGE, so nothing is ever deleted at the target.
        /XJ skips junctions (no loops through "My Music" style links), /FFT tolerates FAT and NAS
        2-second timestamps, /R:1 /W:1 do not hang on a locked file, /XA:ST skips system and temporary
        files. A restore into an existing folder adds /XC /XN /XO: changed, newer and older files are
        excluded, so only missing files are copied and nothing is overwritten. /L lists without copying
        (used to verify).
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Target,
        [string]$LogPath,
        [switch]$NoOverwrite,
        [switch]$ListOnly
    )
    $a = [Collections.Generic.List[string]]::new()
    foreach ($x in @($Source, $Target, '/E', '/COPY:DAT', '/DCOPY:T', '/XJ', '/FFT', '/R:1', '/W:1', '/XA:ST', '/MT:8', '/NP', '/NDL')) { $a.Add($x) }
    if ($NoOverwrite) { foreach ($x in '/XC', '/XN', '/XO') { $a.Add($x) } }
    if ($ListOnly) { $a.Add('/L') }
    if ($LogPath) { $a.Add("/UNILOG+:$LogPath") }
    , $a.ToArray()
}

function Invoke-GuildaBackup {
    <#
    .SYNOPSIS
        Copies every configured folder to the destination, then checks the copy (a robocopy /L pass that
        must find nothing left to copy) and records the result.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param([switch]$NoVerify)
    $c = Get-GuildaBackupConfig
    if (-not $c.Destination) { throw 'No backup destination yet: guilda backup set <drive or network folder>.' }
    if (-not (Test-Path -LiteralPath $c.Destination -PathType Container)) { throw "The destination '$($c.Destination)' is not reachable: plug in the drive or connect to the network." }
    $logDir = Join-Path (Get-GuildaPerformanceDataRoot) 'backup-logs'
    $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
    $log = Join-Path $logDir "$stamp.log"
    if (-not $PSCmdlet.ShouldProcess($c.Destination, "Back up $($c.Folders -join ', ')")) { return }
    $null = New-Item -ItemType Directory -Path $logDir -Force
    $results = foreach ($f in $c.Folders) {
        $r = Resolve-GuildaBackupFolder $f
        if (-not $r.Path -or -not (Test-Path -LiteralPath $r.Path -PathType Container)) { [pscustomobject]@{ Name = $r.Name; Source = $r.Path; Status = 'Missing'; ExitCode = $null }; continue }
        $target = Get-GuildaBackupTarget -Destination $c.Destination -Name $r.Name
        $code = Invoke-GuildaRobocopy -Argument (Get-GuildaRobocopyArgument -Source $r.Path -Target $target -LogPath $log)
        $status = if ($code -ge 8) { 'Failed' } else { 'Copied' }
        if ($status -eq 'Copied' -and -not $NoVerify) {
            $check = Invoke-GuildaRobocopy -Argument (Get-GuildaRobocopyArgument -Source $r.Path -Target $target -ListOnly)
            # With /L, 0 means source and target already match; 1 means files would still be copied
            # (changed during the backup, or not copied). Higher bits are extra files or mismatches.
            $status = if ($check -band 1) { 'Unverified' } elseif ($check -ge 8) { 'Failed' } else { 'Verified' }
        }
        [pscustomobject]@{ Name = $r.Name; Source = $r.Path; Target = $target; Status = $status; ExitCode = $code }
    }
    $results = @($results)
    $ok = -not @($results | Where-Object { $_.Status -in 'Failed' })
    $state = Read-GuildaJsonFile -Path (Get-GuildaBackupStatePath) -Default @{}
    $state.LastRun = (Get-Date).ToUniversalTime().ToString('o')
    $state.LastResult = if ($ok) { 'Ok' } else { 'Failed' }
    if ($ok) { $state.LastSuccess = $state.LastRun }
    $state.Destination = $c.Destination
    $state.Log = $log
    Write-GuildaJsonFile -Path (Get-GuildaBackupStatePath) -Value $state
    [pscustomobject]@{ Ok = $ok; Destination = $c.Destination; Folders = $results; Log = $log }
}

function Get-GuildaBackupStatus {
    <# The last backup: when, whether it worked, its age in days, and whether the destination is reachable now. #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([datetime]$Now = (Get-Date))
    $c = Get-GuildaBackupConfig
    $s = Read-GuildaJsonFile -Path (Get-GuildaBackupStatePath) -Default @{}
    $last = if ($s.ContainsKey('LastSuccess')) { [datetime]$s.LastSuccess } else { $null }
    [pscustomobject]@{
        Destination  = $c.Destination
        Folders      = $c.Folders
        Reachable    = if ($c.Destination) { Test-Path -LiteralPath $c.Destination -PathType Container } else { $false }
        LastSuccess  = if ($last) { $last.ToUniversalTime().ToString('o') } else { $null }
        LastResult   = if ($s.ContainsKey('LastResult')) { $s.LastResult } else { $null }
        AgeDays      = if ($last) { [math]::Floor(($Now.ToUniversalTime() - $last.ToUniversalTime()).TotalDays) } else { $null }
    }
}

function Restore-GuildaBackup {
    <#
    .SYNOPSIS
        Copies a backed-up folder back. By default into a new folder under your profile
        (GuildaRestore\<date>\<name>); with -To into the folder you choose, adding only missing files.
        Never overwrites a file.
    .EXAMPLE
        Restore-GuildaBackup -Folder Documents
    .EXAMPLE
        Restore-GuildaBackup -Folder Documents -To "$env:USERPROFILE\Documents"
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9 ._()-]{1,80}$')][string]$Folder,
        [string]$To
    )
    $c = Get-GuildaBackupConfig
    if (-not $c.Destination) { throw 'No backup destination is configured.' }
    $source = Get-GuildaBackupTarget -Destination $c.Destination -Name $Folder
    if (-not (Test-Path -LiteralPath $source -PathType Container)) { throw "There is no backup of '$Folder' in $($c.Destination)." }
    $target = if ($To) { $To } else { Join-Path ([Environment]::GetFolderPath('UserProfile')) (Join-Path 'GuildaRestore' (Join-Path (Get-Date).ToString('yyyyMMdd-HHmmss') $Folder)) }
    if (-not $PSCmdlet.ShouldProcess($target, "Restore $Folder from $source (no file is overwritten)")) { return }
    $code = Invoke-GuildaRobocopy -Argument (Get-GuildaRobocopyArgument -Source $source -Target $target -NoOverwrite)
    [pscustomobject]@{ Folder = $Folder; From = $source; To = $target; Ok = $code -lt 8; ExitCode = $code }
}

Export-ModuleMember -Function Get-GuildaBackupConfigPath, Get-GuildaBackupStatePath, Resolve-GuildaBackupFolder, Test-GuildaPathInside,
    Get-GuildaBackupConfig, Set-GuildaBackupConfig, Get-GuildaBackupTarget, Invoke-GuildaRobocopy, Get-GuildaRobocopyArgument,
    Invoke-GuildaBackup, Get-GuildaBackupStatus, Restore-GuildaBackup
