# SPDX-License-Identifier: GPL-3.0-or-later
# Stage 06 - inject: copy the GuildaOS layer into the image.
#   %ProgramData%\GuildaOS\layer\provisioning   the provisioning engine and profiles
#   %ProgramData%\GuildaOS\layer\tools\common   its shared helpers
#   %ProgramData%\GuildaOS\setup\PowerShell-x64.msi   (with a first-logon profile or a release bundle)
#   %ProgramData%\GuildaOS\setup\bundle\         the release bundle checked by stage 01 (ADR-0021),
#                                               installed at the first sign-in with Install-GuildaOS.ps1
#   %ProgramData%\GuildaOS\setup\python-*.exe     the python.org installer the bundle's runtime needs
#   %ProgramData%\GuildaOS\layer\local\<pkg>    local packages from -LocalPackagesPath (W9), checked first;
#                                               applied after installing with Invoke-GuildaProvision -LocalPackage
#   %ProgramData%\GuildaOS\layer\build.json     what was built from what
# Drivers from -DriverPath (builder/drivers) are added with Add-WindowsDriver.
# The profile itself runs at the first sign-in (FirstLogonCommands, stage 07): it needs a user,
# and SetupComplete.cmd is skipped by Windows when an OEM product key is used.
[CmdletBinding()]
param([Parameter(Mandatory)][hashtable]$Context)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$guilda = Join-Path $Context.MountDir 'ProgramData/GuildaOS'
$layer = Join-Path $guilda 'layer'
foreach ($d in $layer, (Join-Path $guilda 'logs'), (Join-Path $guilda 'setup')) { $null = New-Item -ItemType Directory -Path $d -Force }

Copy-GuildaDirectory -Source (Join-Path $Context.RepoRoot 'provisioning') -Destination (Join-Path $layer 'provisioning') -Confirm:$false
Copy-GuildaDirectory -Source (Join-Path $Context.RepoRoot 'tools/common') -Destination (Join-Path $layer 'tools/common') -Confirm:$false

$msi = $null
if ($Context['FirstLogonProfile'] -or $Context['BundleDir']) {
    $msi = Join-Path $guilda 'setup/PowerShell-x64.msi'
    Copy-Item -LiteralPath $Context.PowerShellMsiPath -Destination $msi -Force
}

$python = $null
$bundleComponents = @()
if ($Context['BundleDir']) {
    # Checked again: the work folder may have changed since stage 01 (a -Resume, another process).
    Import-Module (Join-Path $Context.RepoRoot 'tools/release/Guilda.Bundle.psm1') -Force
    $check = Test-GuildaBundle -Path $Context.BundleDir
    if (-not $check.Ok) { throw "The release bundle in $($Context.BundleDir) changed since stage 01:`n - $($check.Problems -join "`n - ")" }
    Copy-GuildaDirectory -Source $Context.BundleDir -Destination (Join-Path $guilda 'setup/bundle') -Confirm:$false
    if ($Context['PythonInstallerPath'] -and 'Runtime' -in @($Context.BundleComponents -split ',')) {
        $python = Split-Path -Leaf $Context.PythonInstallerPath
        Copy-Item -LiteralPath $Context.PythonInstallerPath -Destination (Join-Path $guilda "setup/$python") -Force
    }
    $bundleComponents = @($Context.BundleComponents -split ',')
}

# The first sign-in steps, in one script that runs them in order (stage 07 adds the command that starts it).
if ($Context['Unattend'] -and ($Context['FirstLogonProfile'] -or $Context['BundleDir'])) {
    $first = @{ ProfileName = [string]$Context['FirstLogonProfile'] }
    if ($bundleComponents.Count) {
        $first.BundleComponent = $bundleComponents
        $first.Member = $Context.Unattend.UserName
        if ($python) { $first.PythonInstaller = $python }
    }
    [IO.File]::WriteAllText((Join-Path $guilda 'setup/firstlogon.cmd'), (Get-GuildaFirstLogonScript @first), [Text.UTF8Encoding]::new($false))
}

$drivers = 0
if ($Context['DriverPath']) {
    $drivers = @(Get-ChildItem -LiteralPath $Context.DriverPath -Recurse -Filter '*.inf' -File).Count
    if ($drivers -gt 0) { Add-GuildaImageDriver -MountDir $Context.MountDir -DriverPath $Context.DriverPath -Confirm:$false }
}

# W9: local packages, each checked again here (the builder never trusts the folder it is given).
$packages = @()
if ($Context['LocalPackagesPath']) {
    Import-Module (Join-Path $Context.RepoRoot 'provisioning/local/Guilda.LocalPackage.psm1') -Force
    $localDir = Join-Path $layer 'local'
    foreach ($dir in Get-ChildItem -LiteralPath $Context.LocalPackagesPath -Directory) {
        $check = Test-GuildaLocalPackage -Path $dir.FullName -Analyzer IfAvailable -ProfilesRoot (Join-Path $Context.RepoRoot 'provisioning/profiles')
        if (-not $check.Ok) { throw "Local package $($dir.Name) is not valid:`n - $($check.Problems -join "`n - ")" }
        Copy-GuildaDirectory -Source $dir.FullName -Destination (Join-Path $localDir $dir.Name) -Confirm:$false
        $packages += [ordered]@{ name = $check.Name; version = $check.Version; files = @($check.Files | ForEach-Object { [ordered]@{ path = $_.Path; sha256 = $_.Sha256 } }) }
    }
}

[ordered]@{
    schemaVersion = 1; buildId = $Context.BuildId; gitCommit = $Context['GitCommit']; sourceIsoSha256 = $Context['IsoSha256']
    edition = $Context.ImageName; windowsVersion = $Context.WindowsVersion; firstLogonProfile = $Context['FirstLogonProfile']
    localPackages = @($packages)
    bundle = $(if ($Context['BundleDir']) { [ordered]@{ version = $Context.BundleVersion; sha256 = $Context.BundleSha256; signed = [bool]$Context.BundleSigned
                publisher = $Context['BundleSubject']; components = @($Context.BundleComponents -split ','); pythonInstaller = $python } } else { $null })
    createdUtc = (Get-Date).ToUniversalTime().ToString('o')
} | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $layer 'build.json') -Encoding utf8

@{ Status = 'Done'; Message = "Layer injected$(if ($msi) { ' with the PowerShell 7 MSI' }); $drivers driver .inf file(s); $(@($packages).Count) local package(s)$(if ($Context['BundleDir']) { "; GuildaOS $($Context.BundleVersion) bundle$(if ($python) { " and $python" })" })"
    Data = @{ drivers = $drivers; powershellMsi = [bool]$msi; localPackages = @($packages | ForEach-Object { $_.name }); bundle = $Context['BundleVersion']; python = $python } }
