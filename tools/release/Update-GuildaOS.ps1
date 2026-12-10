# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
    The elevated half of 'guilda update' (W10, ADR-0019). Installed in %ProgramFiles%\GuildaOS.
.DESCRIPTION
    'guilda update' downloads a release into the user's folder and checks it, then starts this script
    through UAC with the zip's path and SHA-256 (shown in the prompt). Because the user's folder can change
    after that check, this script:
      1. copies the zip into %ProgramData%\GuildaOS\updates (SYSTEM and Administrators only);
      2. checks the copy's SHA-256 against -Sha256 and refuses on any difference;
      3. unpacks it there, refusing paths that leave the folder, and checks the bundle against its manifest
         and the version against -Version;
      4. runs the bundle's Install-GuildaOS.ps1 for the components already installed.
.EXAMPLE
    pwsh -File "$env:ProgramFiles\GuildaOS\Update-GuildaOS.ps1" -Zip $zip -Sha256 $sha -Version 1.0.0 -Components Runtime,Shell -WhatIf
#>
#Requires -Version 7.4
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$Zip,
    [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{64}$')][string]$Sha256,
    [Parameter(Mandatory)][ValidatePattern('^\d{1,4}\.\d{1,4}\.\d{1,5}(-(alpha|beta|rc)\.[1-9]\d{0,2})?$')][string]$Version,
    # Comma-separated (pwsh -File passes text): the components installed now, e.g. Runtime,PrivSvc,Shell.
    [ValidatePattern('^((Layer|Runtime|PrivSvc|Shell|Terminal|Chat|ClaudeCode)(,|$))*$')][string]$Components = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $IsWindows) { throw 'GuildaOS updates install on Windows.' }
$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Run this elevated (guilda update does).' }
$name = "GuildaOS-$Version-win-x64"
if ((Split-Path -Leaf $Zip) -ne "$name.zip") { throw "Expected $name.zip, got $(Split-Path -Leaf $Zip)." }

$updates = Join-Path $env:ProgramData 'GuildaOS\updates'
if (-not $PSCmdlet.ShouldProcess($updates, "Check and install GuildaOS $Version from $Zip")) { return }

# 1. An admin-only folder, without inherited permissions.
$null = New-Item -ItemType Directory -Path $updates -Force
$acl = [Security.AccessControl.DirectorySecurity]::new()
$acl.SetSecurityDescriptorSddlForm('O:BAG:SYD:PAI(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)')
Set-Acl -LiteralPath $updates -AclObject $acl
Get-ChildItem -LiteralPath $updates -Force | Remove-Item -Recurse -Force

# 2. The copy, and its hash.
$copy = Join-Path $updates "$name.zip"
Copy-Item -LiteralPath $Zip -Destination $copy
$actual = (Get-FileHash -LiteralPath $copy -Algorithm SHA256).Hash.ToLowerInvariant()
if ($actual -ne $Sha256) {
    Remove-Item -LiteralPath $copy -Force
    throw "The update changed after it was checked (SHA-256 $actual, expected $Sha256). Nothing was installed."
}

# 3. Unpack, never outside the folder.
$target = Join-Path $updates 'bundle'
$full = [IO.Path]::GetFullPath($target) + [IO.Path]::DirectorySeparatorChar
Add-Type -AssemblyName System.IO.Compression.FileSystem
$archive = [IO.Compression.ZipFile]::OpenRead($copy)
try {
    foreach ($entry in $archive.Entries) {
        $dest = [IO.Path]::GetFullPath((Join-Path $target $entry.FullName))
        if (-not $dest.StartsWith($full, [StringComparison]::OrdinalIgnoreCase)) { throw "The zip has a path outside its folder: $($entry.FullName)" }
        if ($entry.FullName.EndsWith('/')) { $null = New-Item -ItemType Directory -Path $dest -Force; continue }
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $dest) -Force
        [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $dest, $true)
    }
} finally { $archive.Dispose() }
$bundle = Join-Path $target $name
Import-Module (Join-Path $bundle 'Guilda.Bundle.psm1') -Force
$check = Test-GuildaBundle -Path $bundle
if (-not $check.Ok) { throw "The bundle does not match its manifest:`n - $($check.Problems -join "`n - ")" }
if ($check.Manifest.version -ne $Version) { throw "The bundle is version $($check.Manifest.version), not $Version." }

# 4. Install what is installed now (or the defaults).
$params = @{}
if ($Components) { $params.Component = @($Components.Split(',', [StringSplitOptions]::RemoveEmptyEntries)) }
& (Join-Path $bundle 'Install-GuildaOS.ps1') @params
Write-Host 'You can close this window.'
