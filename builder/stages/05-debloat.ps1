# SPDX-License-Identifier: GPL-3.0-or-later
# Stage 05 - debloat (conservative, ADR-0011): remove from the image the same Store-reinstallable
# Appx packages and disable the same optional features as the provisioning profile (base by
# default). A protected list (Store, winget, Defender UI, WebView2, runtimes, system apps) can
# never be removed, whatever the profile says.
[CmdletBinding()]
param([Parameter(Mandatory)][hashtable]$Context)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$definition = Get-GuildaProfile -Name $Context.DebloatProfile -ProfilesRoot (Join-Path $Context.RepoRoot 'provisioning/profiles')
$appxNames = @($definition.Settings | Where-Object { $_.Type -eq 'AppxPackage' } | ForEach-Object { $_.Name })
$features = @($definition.Settings | Where-Object { $_.Type -eq 'OptionalFeature' -and $_.State -eq 'Disabled' } | ForEach-Object { $_.FeatureName })

foreach ($n in $appxNames) { if (Test-GuildaProtectedAppx -Name $n) { throw "Profile '$($Context.DebloatProfile)' asks to remove '$n', which is protected and never removed from an image." } }
foreach ($f in $features) { if (Test-GuildaProtectedFeature -Name $f) { throw "Profile '$($Context.DebloatProfile)' asks to disable '$f', which is protected." } }

$provisioned = @(Get-GuildaImageAppx -MountDir $Context.MountDir)
$removed = [System.Collections.Generic.List[string]]::new()
$absent = [System.Collections.Generic.List[string]]::new()
foreach ($n in $appxNames) {
    $found = @($provisioned | Where-Object DisplayName -EQ $n)
    if ($found.Count -eq 0) { $absent.Add($n); continue }
    foreach ($p in $found) { Remove-GuildaImageAppx -MountDir $Context.MountDir -PackageName $p.PackageName -Confirm:$false }
    $removed.Add($n)
}

$disabled = [System.Collections.Generic.List[string]]::new()
foreach ($f in $features) {
    if ((Get-GuildaImageFeatureState -MountDir $Context.MountDir -FeatureName $f) -eq 'Enabled') {
        Disable-GuildaImageFeature -MountDir $Context.MountDir -FeatureName $f -Confirm:$false
        $disabled.Add($f)
    }
}

@{ Status = 'Done'; Message = "Removed $($removed.Count) app(s), disabled $($disabled.Count) feature(s); $($absent.Count) app(s) were not in the image"
    Data = @{ removed = @($removed); notInImage = @($absent); disabledFeatures = @($disabled) } }
