# SPDX-License-Identifier: GPL-3.0-or-later
# Stage 02 - extract: copy the ISO contents to the work directory and pick the edition.
# install.esd is exported to install.wim (an ESD cannot be serviced in place).
[CmdletBinding()]
param([Parameter(Mandatory)][hashtable]$Context)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$extract = $Context.ExtractDir
if ((Test-Path -LiteralPath $extract) -and (Get-ChildItem -LiteralPath $extract -Force | Select-Object -First 1)) {
    throw "$extract is not empty. Start a new build (new -BuildId) or remove the old work directory."
}
$null = New-Item -ItemType Directory -Path $extract -Force

$root = Mount-GuildaIso -Path $Context.IsoPath -Confirm:$false
try { Copy-GuildaDirectory -Source $root -Destination $extract -Confirm:$false }
finally { Dismount-GuildaIso -Path $Context.IsoPath -Confirm:$false }

# Files copied from an ISO are read-only; DISM and the later stages need to write them.
Get-ChildItem -LiteralPath $extract -Recurse -File -Force | Where-Object IsReadOnly | ForEach-Object { $_.IsReadOnly = $false }

$wim = Join-Path $extract 'sources/install.wim'
$esd = Join-Path $extract 'sources/install.esd'
$source = if (Test-Path -LiteralPath $wim) { $wim } elseif (Test-Path -LiteralPath $esd) { $esd } else { throw 'Neither sources\install.wim nor sources\install.esd was found: is this a Windows installation ISO?' }

$images = @(Get-GuildaWimImage -ImagePath $source)
$image = $images | Where-Object Name -EQ $Context.ImageName | Select-Object -First 1
if (-not $image) { throw "Edition '$($Context.ImageName)' is not in this ISO. Available: $(($images.Name) -join '; ')" }

if ($source -eq $esd) {
    Export-GuildaWimImage -SourceImagePath $esd -SourceIndex $image.Index -DestinationImagePath $wim -Confirm:$false
    Remove-Item -LiteralPath $esd -Force
    $Context.ImageIndex = 1
} else {
    $Context.ImageIndex = [int]$image.Index
}
$Context.InstallWim = $wim

@{ Status = 'Done'; Message = "Extracted; edition '$($image.Name)' (index $($Context.ImageIndex))"
    Data = @{ edition = $image.Name; index = $Context.ImageIndex; sourceFormat = [IO.Path]::GetExtension($source) } }
