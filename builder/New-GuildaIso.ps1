# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
    Builds a local GuildaOS installation ISO from YOUR official Windows 11 ISO (phase B, W3).
.DESCRIPTION
    Runs builder/stages/01-verify ... 10-iso (ADR-0011):
      01 verify     elevation, free space, ADK oscdimg, ISO SHA-256 vs Microsoft's published hash, and the
                    release bundle (SHA256SUMS, manifest, signature, version) and Python installer if given
      02 extract    copy the media, pick the edition (ESD -> WIM)
      03 mount      mount install.wim
      04 updates    integrate the updates of builder/manifests/updates.json (hash + signature checked)
      05 debloat    remove the base profile's Store-reinstallable apps (protected list enforced)
      06 inject     copy the GuildaOS layer (+ PowerShell 7 MSI, drivers, local packages, release bundle,
                    Python installer) to %ProgramData%\GuildaOS
      07 unattend   autounattend.xml with a local account; at the first sign-in: PowerShell 7, Python and
                    GuildaOS from the bundle (ADR-0021), then the first-logon profile
      08 cleanup    StartComponentCleanup (no ResetBase)
      09 export     save, unmount and export the edition alone
      10 iso        hybrid BIOS+UEFI ISO with the original, signed boot files, plus its SHA-256

    Work files go to work\<BuildId> and the ISO to out\ (both git-ignored). If a stage fails while
    the image is mounted, it is unmounted discarding the changes. The ISO is for this machine only:
    never publish or share it (ADR-0002). Test it in a VM before any physical PC (spec 16.7).

    -WhatIf runs only the read-only checks of stage 01 and prints the plan.
.EXAMPLE
    # VM build: unattended, wipes the VM disk, applies the base profile at first sign-in
    .\builder\New-GuildaIso.ps1 -IsoPath D:\iso\Win11_26H2_Spanish_x64.iso -ExpectedSha256 <sha256> `
        -ImageName 'Windows 11 Pro' -PowerShellMsiPath D:\dl\PowerShell-7.6.0-win-x64.msi `
        -UnattendUserName guilda -DiskMode WipeDisk0 -ConfirmWipeDisk0 -NoBootPrompt
.EXAMPLE
    # Final ISO (ADR-0021): the GuildaOS release inside, installed at the first sign-in with the full profile
    .\builder\New-GuildaIso.ps1 -IsoPath D:\iso\Win11_26H2_Spanish_x64.iso -ExpectedSha256 <sha256> `
        -ImageName 'Windows 11 Pro' -PowerShellMsiPath D:\dl\PowerShell-7.6.0-win-x64.msi `
        -ReleaseBundlePath D:\dl\GuildaOS-1.0.0-rc.1-win-x64.zip -PythonInstallerPath D:\dl\python-3.14.2-amd64.exe `
        -FirstLogonProfile full -UnattendUserName guilda
.EXAMPLE
    # The same, but a menu at the first sign-in asks which profile to apply (it suggests one from the hardware)
    .\builder\New-GuildaIso.ps1 ... -FirstLogonProfile ask -UnattendUserName guilda
.EXAMPLE
    # Interactive install media (Setup asks everything), no first-logon automation
    .\builder\New-GuildaIso.ps1 -IsoPath D:\iso\win11.iso -ExpectedSha256 <sha256> -ImageName 'Windows 11 Pro' -FirstLogonProfile ''
.EXAMPLE
    # Re-run from stage 10 of an earlier build (after fixing the ADK, for example)
    .\builder\New-GuildaIso.ps1 -Resume 20261210-1530 -From 10
#>
#Requires -Version 7.4
[CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'New')]
param(
    [Parameter(ParameterSetName = 'New', Mandatory)][string]$IsoPath,
    [Parameter(ParameterSetName = 'New')][string]$ExpectedSha256,
    [Parameter(ParameterSetName = 'New', Mandatory)][ValidatePattern('^[A-Za-z0-9 ()-]{3,64}$')][string]$ImageName,
    [Parameter(ParameterSetName = 'New')][ValidatePattern('^\d{2}H\d$')][string]$WindowsVersion = '26H2',
    [Parameter(ParameterSetName = 'New')][ValidatePattern('^$|^[a-z0-9][a-z0-9-]{0,31}$')][string]$FirstLogonProfile = 'base',
    [Parameter(ParameterSetName = 'New')][string]$PowerShellMsiPath,
    [Parameter(ParameterSetName = 'New')][ValidatePattern('^[a-z0-9][a-z0-9-]{0,31}$')][string]$DebloatProfile = 'base',
    [Parameter(ParameterSetName = 'New')][string]$DriverPath,
    # W9 (ADR-0018): a folder of local packages (Guilda.Local.<Name>\), each checked, copied to layer\local.
    [Parameter(ParameterSetName = 'New')][string]$LocalPackagesPath,
    # ADR-0021: a GuildaOS release zip (with SHA256SUMS next to it, or -ReleaseBundleSha256), checked,
    # copied into the image and installed at the first sign-in (with -UnattendUserName).
    [Parameter(ParameterSetName = 'New')][string]$ReleaseBundlePath,
    [Parameter(ParameterSetName = 'New')][ValidatePattern('^[0-9A-Fa-f]{64}$')][string]$ReleaseBundleSha256,
    [Parameter(ParameterSetName = 'New')][ValidateSet('Layer', 'Runtime', 'PrivSvc', 'Shell', 'Terminal', 'Chat', 'ClaudeCode')]
    [string[]]$BundleComponent = @('Runtime', 'PrivSvc', 'Shell', 'Terminal', 'Chat', 'ClaudeCode'),
    # The python.org Windows x64 installer (python-X.Y.Z-amd64.exe) of the wheelhouse's Python, for the runtime.
    [Parameter(ParameterSetName = 'New')][string]$PythonInstallerPath,
    [Parameter(ParameterSetName = 'New')][string]$UnattendUserName,
    [Parameter(ParameterSetName = 'New')][ValidateSet('es-ES', 'ca-ES', 'en-US')][string]$UILanguage = 'es-ES',
    [Parameter(ParameterSetName = 'New')][ValidatePattern('^[A-Za-z0-9][A-Za-z0-9-]{0,14}$')][string]$ComputerName = 'GUILDAOS',
    [Parameter(ParameterSetName = 'New')][ValidateSet('Interactive', 'WipeDisk0')][string]$DiskMode = 'Interactive',
    [Parameter(ParameterSetName = 'New')][switch]$ConfirmWipeDisk0,
    [Parameter(ParameterSetName = 'New')][switch]$NoBootPrompt,
    [Parameter(ParameterSetName = 'New')][string]$AdkRoot,
    [Parameter(ParameterSetName = 'New')][ValidatePattern('^[A-Za-z0-9-]{1,32}$')][string]$BuildId = (Get-Date -Format 'yyyyMMdd-HHmm'),

    [Parameter(ParameterSetName = 'Resume', Mandatory)][ValidatePattern('^[A-Za-z0-9-]{1,32}$')][string]$Resume,
    [ValidateRange(1, 10)][int]$From = 1,
    [ValidateRange(1, 10)][int]$To = 10,

    [string]$WorkRoot = (Join-Path $PSScriptRoot '../work'),
    [string]$OutputDirectory = (Join-Path $PSScriptRoot '../out')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Guilda.Builder.psm1') -Force
if (-not $IsWindows) { throw 'The ISO builder runs on Windows (DISM, Windows ADK).' }

$repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$stages = Join-Path $PSScriptRoot 'stages'

if ($PSCmdlet.ParameterSetName -eq 'Resume') {
    $workDir = Join-Path $WorkRoot $Resume
    $saved = Join-Path $workDir 'context.json'
    if (-not (Test-Path -LiteralPath $saved)) { throw "No saved build '$Resume' in $WorkRoot." }
    if ($From -eq 1) { throw 'With -Resume, give -From (the stage to start again from).' }
    $context = @{}
    (Get-Content -LiteralPath $saved -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $context[$_.Name] = $_.Value }
    if ($From -le 7 -and $context['WantsUnattend']) { throw 'Resuming at or before stage 07 would need the unattend password again: start a new build instead.' }
} else {
    $workDir = Join-Path ([IO.Path]::GetFullPath($WorkRoot)) $BuildId
    if (Test-Path -LiteralPath (Join-Path $workDir 'build.json')) { throw "Build '$BuildId' already exists in $WorkRoot. Use another -BuildId or -Resume." }
    $gitCommit = try { (& git -C $repo rev-parse --short HEAD 2>$null) } catch { $null }
    $context = @{
        BuildId = $BuildId; RepoRoot = $repo; WorkDir = $workDir
        ExtractDir = (Join-Path $workDir 'media'); MountDir = (Join-Path $workDir 'mount'); UpdatesDir = (Join-Path ([IO.Path]::GetFullPath($WorkRoot)) 'updates-cache')
        OutputDir = [IO.Path]::GetFullPath($OutputDirectory); IsoPath = (Resolve-Path -LiteralPath $IsoPath).ProviderPath
        ExpectedSha256 = $ExpectedSha256; IsoManifestPath = (Join-Path $PSScriptRoot 'manifests/iso-hashes.json')
        UpdatesManifestPath = (Join-Path $PSScriptRoot 'manifests/updates.json')
        ImageName = $ImageName; WindowsVersion = $WindowsVersion; FirstLogonProfile = $FirstLogonProfile; DebloatProfile = $DebloatProfile
        ReleaseBundlePath = $(if ($ReleaseBundlePath) { (Resolve-Path -LiteralPath $ReleaseBundlePath).ProviderPath }); ReleaseBundleSha256 = $ReleaseBundleSha256
        BundleComponents = ($BundleComponent -join ','); PythonInstallerPath = $(if ($PythonInstallerPath) { (Resolve-Path -LiteralPath $PythonInstallerPath).ProviderPath })
        PowerShellMsiPath = $PowerShellMsiPath; DriverPath = $DriverPath; LocalPackagesPath = $LocalPackagesPath; AdkRoot = $AdkRoot; NoBootPrompt = [bool]$NoBootPrompt
        Label = 'GUILDAOS_W11'; MinFreeGB = 40; GitCommit = "$gitCommit"; Mounted = $false
    }
    if ($UnattendUserName) {
        $pw1 = Read-Host -AsSecureString "Password for the local account '$UnattendUserName' (min. 8 characters)"
        $pw2 = Read-Host -AsSecureString 'Repeat the password'
        if ([Net.NetworkCredential]::new('', $pw1).Password -cne [Net.NetworkCredential]::new('', $pw2).Password) { throw 'Passwords do not match.' }
        $context.Unattend = @{ UserName = $UnattendUserName; Password = $pw1; UILanguage = $UILanguage; ComputerName = $ComputerName
            DiskMode = $DiskMode; ConfirmWipeDisk0 = [bool]$ConfirmWipeDisk0; ForcePasswordChange = $true }
        $context.WantsUnattend = $true
    } elseif ($FirstLogonProfile -or $ReleaseBundlePath) {
        Write-Warning "Without -UnattendUserName there is no autounattend.xml: nothing runs at the first sign-in. Apply the profile and run setup\bundle\Install-GuildaOS.ps1 after installing."
    }
}

if ($WhatIfPreference) {
    # Stage 01 only reads; its report goes to a throw-away folder so the real build can reuse the id.
    $context.WorkDir = Join-Path ([IO.Path]::GetTempPath()) "guilda-whatif-$([guid]::NewGuid().ToString('N'))"
    try { $null = Invoke-GuildaBuild -Context $context -StagesRoot $stages -From 1 -To 1 }
    finally { Remove-Item -LiteralPath $context.WorkDir -Recurse -Force -ErrorAction SilentlyContinue }
    Write-Host 'Checks passed. The build would run these stages:'
    Get-GuildaBuildStage -StagesRoot $stages | Where-Object { $_.Number -ge $From -and $_.Number -le $To } | ForEach-Object { Write-Host "  $($_.Name)" }
    return
}

$result = Invoke-GuildaBuild -Context $context -StagesRoot $stages -From $From -To $To
$result.stages | ForEach-Object { [pscustomobject]$_ } | Format-Table -AutoSize stage, status, seconds, message | Out-String -Width 220 | Write-Host
if ($context['OutputIso']) {
    Write-Host "ISO: $($context.OutputIso)"
    Write-Host "SHA-256: $($context.OutputSha256)"
    Write-Host 'Next: test it in a VM, e.g. New-GuildaTestVM -IsoPath <iso> -ExpectedSha256 <sha256> (docs/user/*/builder*.md).'
}
Write-Host "Report: $(Join-Path $workDir 'build.json'). Remove $workDir when you no longer need it (it holds a full copy of the media)."
