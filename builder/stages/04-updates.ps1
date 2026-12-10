# SPDX-License-Identifier: GPL-3.0-or-later
# Stage 04 - updates: integrate the updates of builder/manifests/updates.json for this version.
# Every file is downloaded from Microsoft Update, checked against the manifest SHA-256 and against a
# valid Microsoft signature. Checkpoint cumulative updates are not applied one by one: they sit in
# the same folder as the target LCU, and DISM installs the ones it needs, in order, when the LCU is
# added (Microsoft's documented method). Order: SSU, LCU (with its checkpoints), .NET.
[CmdletBinding()]
param([Parameter(Mandatory)][hashtable]$Context)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not $Context['UpdatesManifestPath'] -or -not (Test-Path -LiteralPath $Context.UpdatesManifestPath)) {
    return @{ Status = 'Skipped'; Message = 'No update manifest: Windows Update will bring the system up to date after installing.' }
}
$manifest = Get-GuildaUpdateManifest -Path $Context.UpdatesManifestPath
$updates = @($manifest.updates | Where-Object { $_ -and $_.windowsVersion -eq $Context.WindowsVersion } | Sort-Object { [int]$_.order })
if ($updates.Count -eq 0) {
    return @{ Status = 'Skipped'; Message = "No updates for $($Context.WindowsVersion) in the manifest: Windows Update will bring the system up to date after installing." }
}

$folders = @{ SSU = 'ssu'; Checkpoint = 'lcu'; LCU = 'lcu'; DotNet = 'dotnet' }
$files = @{}
foreach ($u in $updates) {
    $dir = Join-Path $Context.UpdatesDir "$($Context.WindowsVersion)/$($folders[$u.kind])"
    $file = Join-Path $dir $u.fileName
    $cached = (Test-Path -LiteralPath $file) -and ((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -eq $u.sha256.ToUpperInvariant())
    if (-not $cached) {
        Write-GuildaLog -Component builder -Message "Downloading $($u.kb) ($($u.kind))..."
        Save-GuildaDownload -Url $u.url -Destination $file -Confirm:$false
        $hash = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash
        if ($hash -ne $u.sha256.ToUpperInvariant()) {
            Remove-Item -LiteralPath $file -Force
            throw "$($u.kb): SHA-256 mismatch (expected $($u.sha256.ToLowerInvariant()), got $($hash.ToLowerInvariant())). Check the manifest against the Microsoft Update Catalog."
        }
    }
    if (-not (Test-GuildaMicrosoftSignature -Path $file)) { throw "$($u.kb): $file does not carry a valid Microsoft signature." }
    $files[$u.kb] = $file
}

$applied = [System.Collections.Generic.List[string]]::new()
foreach ($u in $updates | Where-Object kind -NE 'Checkpoint') {
    Write-GuildaLog -Component builder -Message "Adding $($u.kb) ($($u.kind)) to the image (this takes a while)..."
    Add-GuildaImagePackage -MountDir $Context.MountDir -PackagePath $files[$u.kb] -Confirm:$false
    $applied.Add($u.kb)
}
$checkpoints = @($updates | Where-Object kind -EQ 'Checkpoint' | ForEach-Object kb)

@{ Status = 'Done'; Message = "Applied $($applied -join ', ')$(if ($checkpoints) { " (checkpoints available: $($checkpoints -join ', '))" })"
    Data = @{ applied = @($applied); checkpoints = $checkpoints } }
