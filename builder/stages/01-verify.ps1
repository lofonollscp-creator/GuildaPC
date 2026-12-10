# SPDX-License-Identifier: GPL-3.0-or-later
# Stage 01 - verify: every check before the image is touched (only <WorkDir>\bundle is written).
# Elevation, free space, Windows ADK oscdimg, the ISO's SHA-256 against Microsoft's published hash,
# the update manifest and, if a first-logon profile or a release bundle is requested, the PowerShell 7
# MSI signature. A release bundle (ADR-0021) is checked here, before the long stages: the zip against
# SHA256SUMS, every file against its manifest.json (and the publisher signature of a signed release),
# its version against this repository's VERSION, and the python.org installer the runtime needs
# (Python Software Foundation signature, the wheelhouse's Python version). Its unpacked copy goes to
# <WorkDir>\bundle for stage 06.
# (Run by Invoke-GuildaBuild inside the Guilda.Builder module; no #Requires on purpose.)
[CmdletBinding()]
param([Parameter(Mandatory)][hashtable]$Context)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not (Test-GuildaIsAdministrator)) { throw 'The builder needs an elevated PowerShell 7 session (DISM).' }

$free = Get-GuildaFreeSpaceGB -Path $Context.WorkDir
if ($free -lt $Context.MinFreeGB) { throw "Only $free GB free for $($Context.WorkDir); the build needs at least $($Context.MinFreeGB) GB." }

$oscdimg = Find-GuildaOscdimg -AdkRoot $Context['AdkRoot']
if (-not $oscdimg) {
    throw 'oscdimg.exe not found. Install the Windows ADK with only the "Deployment Tools" feature (https://learn.microsoft.com/windows-hardware/get-started/adk-install), or pass -AdkRoot.'
}
$Context.OscdimgPath = $oscdimg

# Never skipped in the builder: only official, untouched media are used as input.
$iso = Assert-GuildaIsoHash -Path $Context.IsoPath -ExpectedSha256 $Context['ExpectedSha256'] -ManifestPath $Context.IsoManifestPath -Component builder
$Context.IsoSha256 = $iso.Sha256

$updates = 0
if ($Context['UpdatesManifestPath'] -and (Test-Path -LiteralPath $Context.UpdatesManifestPath)) {
    $m = Get-GuildaUpdateManifest -Path $Context.UpdatesManifestPath
    $updates = @($m.updates | Where-Object { $_ -and $_.windowsVersion -eq $Context.WindowsVersion }).Count
}

$bundle = $null
if ($Context['ReleaseBundlePath']) {
    Import-Module (Join-Path $Context.RepoRoot 'tools/release/Guilda.Bundle.psm1') -Force
    $zip = (Resolve-Path -LiteralPath $Context.ReleaseBundlePath).ProviderPath
    $zipName = Split-Path -Leaf $zip
    $expected = $Context['ReleaseBundleSha256']
    if (-not $expected) {
        $sums = Join-Path (Split-Path -Parent $zip) 'SHA256SUMS'
        if (-not (Test-Path -LiteralPath $sums -PathType Leaf)) { throw "No SHA256SUMS next to ${zipName}: download it from the same release, or pass -ReleaseBundleSha256." }
        $expected = Get-GuildaSha256SumsEntry -Path $sums -FileName $zipName
        if (-not $expected) { throw "SHA256SUMS does not list $zipName." }
    }
    $actual = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actual -ne $expected.ToLowerInvariant()) { throw "$zipName SHA-256 mismatch (expected $($expected.ToLowerInvariant()), got $actual). Download it again." }

    $dir = Expand-GuildaReleaseBundle -ZipPath $zip -Destination (Join-Path $Context.WorkDir 'bundle') -Confirm:$false -WhatIf:$false
    $check = Test-GuildaBundle -Path $dir
    if (-not $check.Ok) { throw "The release bundle does not match its manifest.json:`n - $($check.Problems -join "`n - ")" }
    $manifest = $check.Manifest
    $subject = $null
    if ($manifest.signed) {
        $sig = Test-GuildaBundleSignature -Path $dir -Component @($manifest.components)
        if (-not $sig.Ok) { throw "The release says it is signed, but:`n - $($sig.Problems -join "`n - ")" }
        $subject = $sig.Subject
    } else {
        Write-GuildaLog -Level Warning -Component builder -Message "GuildaOS $($manifest.version) is not code-signed (ADR-0019). Its SHA-256 matched; check its build attestation too: gh attestation verify $zipName --repo <owner>/<repo>"
    }
    $repoVersion = (Get-Content -Raw -LiteralPath (Join-Path $Context.RepoRoot 'VERSION')).Trim()
    if ($manifest.version -ne $repoVersion) {
        throw "The bundle is GuildaOS $($manifest.version), but this checkout is $repoVersion. Check out the tag v$($manifest.version) (the ISO's layer and the bundle must be the same release)."
    }
    $components = @(Resolve-GuildaInstallComponent -Requested @(($Context['BundleComponents'] ?? '') -split ',' | Where-Object { $_ }))
    $needs = @{ PrivSvc = 'PrivSvc'; Shell = 'Shell'; Chat = 'Chat'; Runtime = 'Wheelhouse' }
    foreach ($c in $components) {
        if ($needs.ContainsKey($c) -and $needs[$c] -notin @($manifest.components)) { throw "This bundle has no $($needs[$c]) component, needed by $c." }
    }
    if ('Runtime' -in $components) {
        $installer = $Context['PythonInstallerPath']
        if (-not $installer -or -not (Test-Path -LiteralPath $installer -PathType Leaf)) {
            throw "The runtime needs Python for all users: download the Windows installer (64-bit) of the wheelhouse's Python from https://www.python.org/downloads/windows/ and pass -PythonInstallerPath."
        }
        $want = Get-GuildaWheelhousePython -Wheelhouse (Join-Path $dir 'wheelhouse')
        $have = Get-GuildaPythonInstallerVersion -FileName (Split-Path -Leaf $installer)
        if (-not $have) { throw "$(Split-Path -Leaf $installer) is not a python.org Windows x64 installer name (python-X.Y.Z-amd64.exe)." }
        if ($have -ne $want) { throw "The wheelhouse was built for Python $want, but the installer is Python $have." }
        if (-not (Test-GuildaPublisherSignature -Path $installer -Organization 'Python Software Foundation')) { throw "$installer is not validly signed by the Python Software Foundation." }
    }
    $Context.BundleDir = $dir
    $Context.BundleVersion = [string]$manifest.version
    $Context.BundleSigned = [bool]$manifest.signed
    $Context.BundleSubject = "$subject"
    $Context.BundleSha256 = $actual
    $Context.BundleComponents = $components -join ','
    $bundle = $manifest.version
}

if ($Context['FirstLogonProfile'] -or $bundle) {
    if (-not $Context['PowerShellMsiPath'] -or -not (Test-Path -LiteralPath $Context.PowerShellMsiPath -PathType Leaf)) {
        throw 'A first-logon profile or a release bundle needs the PowerShell 7 x64 MSI: download it from https://github.com/PowerShell/PowerShell/releases and pass -PowerShellMsiPath (or use -FirstLogonProfile "" to skip).'
    }
    if (-not (Test-GuildaMicrosoftSignature -Path $Context.PowerShellMsiPath)) { throw "$($Context.PowerShellMsiPath) is not signed by Microsoft." }
}

@{ Status = 'Done'; Message = "ISO verified ($($iso.Sha256)), $free GB free, $updates update(s) for $($Context.WindowsVersion)$(if ($bundle) { "; GuildaOS $bundle bundle verified" })"
    Data = @{ isoSha256 = $iso.Sha256; freeGB = $free; oscdimg = $oscdimg; updates = $updates; bundle = $bundle } }
