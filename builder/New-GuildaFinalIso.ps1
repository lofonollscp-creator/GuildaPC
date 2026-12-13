# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
    Builds the final GuildaOS ISO in one command (ADR-0021): it gets and checks everything, then runs
    New-GuildaIso.ps1 with every GuildaOS component. At the first sign-in a menu asks which profile to
    apply, suggesting one from the PC's hardware (-Profile ask, the default); -Profile fixes it instead.
.DESCRIPTION
    You supply only your official Windows 11 ISO and the SHA-256 that Microsoft's download page shows.
    This script, from a checkout of the release's tag, in an elevated PowerShell 7:
      1. downloads the GuildaOS release zip and SHA256SUMS of this checkout's VERSION with the GitHub CLI,
         from the release vX.Y.Z (default) or from the artifact of a release workflow run (-RunId);
      2. checks the zip's build attestation (gh attestation verify): it must come from this repository's
         workflow;
      3. downloads the PowerShell 7 x64 MSI (GitHub) and the python.org installer, unless already there;
      4. runs New-GuildaIso.ps1, whose stage 01 checks the ISO hash, SHA256SUMS, every file of the bundle,
         its version, and the Microsoft and Python Software Foundation signatures, before anything else.
    Downloads go to work\downloads (git-ignored), the ISO to out\. -Target VM erases disk 0 of the
    machine it boots on without asking: use it only in a VM. -Target PC lets Setup ask for the disk.
    With -WhatIf it still downloads and checks everything (steps 1-3 and stage 01), but builds nothing.
.EXAMPLE
    .\builder\New-GuildaFinalIso.ps1 -IsoPath D:\iso\Win11_26H2_Spanish_x64.iso -ExpectedSha256 <sha256> -UnattendUserName guilda -Target VM -WhatIf
.EXAMPLE
    .\builder\New-GuildaFinalIso.ps1 -IsoPath D:\iso\Win11_26H2_Spanish_x64.iso -ExpectedSha256 <sha256> -UnattendUserName guilda -Target VM
.EXAMPLE
    # From a release workflow run started by hand (Actions > release > Run workflow), before tagging
    .\builder\New-GuildaFinalIso.ps1 -IsoPath D:\iso\win11.iso -ExpectedSha256 <sha256> -UnattendUserName guilda -Target VM -RunId 123456789
#>
#Requires -Version 7.4
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$IsoPath,
    [Parameter(Mandatory)][ValidatePattern('^[0-9A-Fa-f]{64}$')][string]$ExpectedSha256,
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._-]{0,19}$')][string]$UnattendUserName,
    [Parameter(Mandatory)][ValidateSet('VM', 'PC')][string]$Target,
    [ValidatePattern('^[A-Za-z0-9 ()-]{3,64}$')][string]$ImageName = 'Windows 11 Pro',
    [ValidateSet('es-ES', 'ca-ES', 'en-US')][string]$UILanguage = 'es-ES',
    # ask: a menu at the first sign-in (suggests one from the hardware); or a fixed profile.
    [Alias('Profile')][ValidateSet('ask', 'base', 'lite', 'standard', 'full', 'business', 'gaming')][string]$ProfileName = 'ask',
    # The GitHub repository (owner/repo) of the release; default: the 'origin' remote of this checkout.
    [ValidatePattern('^[A-Za-z0-9-]{1,39}/[A-Za-z0-9._-]{1,100}$')][string]$Repository,
    # Take the bundle from this release workflow run's artifact instead of the release vX.Y.Z.
    [ValidateRange(1, [long]::MaxValue)][long]$RunId,
    # Checked when written (2026-12-10): the newest PowerShell 7.6 (LTS) and Python 3.14 tags.
    [ValidatePattern('^\d+\.\d+\.\d+$')][string]$PowerShellVersion = '7.6.11',
    [ValidatePattern('^3\.\d{1,2}\.\d{1,2}$')][string]$PythonVersion = '3.14.11',
    [string]$DownloadDirectory = (Join-Path $PSScriptRoot '../work/downloads')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $IsWindows) { throw 'The ISO builder runs on Windows (DISM, Windows ADK).' }
Import-Module (Join-Path $PSScriptRoot 'Guilda.Builder.psm1') -Force

$repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$version = (Get-Content -Raw -LiteralPath (Join-Path $repo 'VERSION')).Trim()
if (-not $Repository) {
    $Repository = Get-GuildaGitHubRepository -RemoteUrl "$(& git -C $repo remote get-url origin 2>$null)"
    if (-not $Repository) { throw "The 'origin' remote of $repo is not a GitHub repository: pass -Repository owner/repo." }
}
if (-not (Get-Command gh -ErrorAction SilentlyContinue)) { throw 'The GitHub CLI (gh) is needed: winget install GitHub.cli, then gh auth login.' }

function Invoke-Gh {
    param([string[]]$Arguments)
    & gh @Arguments
    if ($LASTEXITCODE -ne 0) { throw "gh $($Arguments[0..1] -join ' ') failed (exit code $LASTEXITCODE)." }
}

$dl = [IO.Path]::GetFullPath($DownloadDirectory)
$null = New-Item -ItemType Directory -Path $dl -Force
$zipName = "GuildaOS-$version-win-x64.zip"
$bundleDir = Join-Path $dl "guildaos-$version$(if ($RunId) { "-run$RunId" })"
$zip = Join-Path $bundleDir $zipName

# 1. The GuildaOS release, always fetched again (a stale copy would be refused by stage 01 anyway).
if (Test-Path -LiteralPath $bundleDir) { Remove-Item -LiteralPath $bundleDir -Recurse -Force }
$null = New-Item -ItemType Directory -Path $bundleDir -Force
if ($RunId) {
    Write-GuildaLog -Component builder -Message "Downloading the artifact GuildaOS-$version of run $RunId from $Repository"
    Invoke-Gh @('run', 'download', "$RunId", '--repo', $Repository, '--name', "GuildaOS-$version", '--dir', $bundleDir)
} else {
    Write-GuildaLog -Component builder -Message "Downloading release v$version from $Repository"
    Invoke-Gh @('release', 'download', "v$version", '--repo', $Repository, '--pattern', $zipName, '--pattern', 'SHA256SUMS', '--dir', $bundleDir)
}
foreach ($f in $zip, (Join-Path $bundleDir 'SHA256SUMS')) {
    if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { throw "$(Split-Path -Leaf $f) is not in the download. Is the release (or run) for GuildaOS $version?" }
}

# 2. Where it was built: this repository's workflow, or nothing.
Write-GuildaLog -Component builder -Message "Checking the build attestation of $zipName"
Invoke-Gh @('attestation', 'verify', $zip, '--repo', $Repository)

# 3. PowerShell 7 and Python (their signatures are checked by stage 01).
$files = @{}
foreach ($d in Get-GuildaFinalIsoDownload -PowerShellVersion $PowerShellVersion -PythonVersion $PythonVersion) {
    $path = Join-Path $dl $d.FileName
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        Write-GuildaLog -Component builder -Message "Downloading $($d.FileName)"
        Save-GuildaDownload -Url $d.Url -Destination $path -Confirm:$false -WhatIf:$false
    }
    $files[$d.Name] = $path
}

# 4. The ISO.
$params = Get-GuildaFinalIsoParameter -Target $Target -IsoPath $IsoPath -ExpectedSha256 $ExpectedSha256 -ImageName $ImageName `
    -UnattendUserName $UnattendUserName -PowerShellMsiPath $files.PowerShell -ReleaseBundlePath $zip -PythonInstallerPath $files.Python -ProfileName $ProfileName -UILanguage $UILanguage
if ($Target -eq 'VM') { Write-Warning 'This ISO ERASES disk 0 of the machine it boots on, without asking. Use it only in a VM.' }
& (Join-Path $PSScriptRoot 'New-GuildaIso.ps1') @params -WhatIf:$WhatIfPreference
