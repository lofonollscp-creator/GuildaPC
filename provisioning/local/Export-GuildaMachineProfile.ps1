# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
    Turns this PC's applications into a local package (W11, ADR-0022), so other PCs can get the same set:
    the shipped profiles you name, plus every winget application installed here that they do not already
    include.
.DESCRIPTION
    Runs 'winget export' (winget community source only), writes Guilda.Local.<Name>\package.psd1 and a
    README into -OutDirectory (default: your local package repository, ~\guildaos-local), and checks the result
    with Test-GuildaLocalPackage. It never copies settings, files, keys or accounts: only application ids.
    Review package.psd1 before using it, and delete the lines of anything you do not want everywhere.

    On the other PC (elevated PowerShell 7), from the folder that holds the package:
        .\provisioning\Invoke-GuildaProvision.ps1 -LocalPackage Guilda.Local.<Name> -LocalRoot <folder> -WhatIf
.EXAMPLE
    .\provisioning\local\Export-GuildaMachineProfile.ps1 -Name Oficina -Includes business
.EXAMPLE
    .\provisioning\local\Export-GuildaMachineProfile.ps1 -Name Oficina -WinGetExport D:\apps.json -OutDirectory D:\usb
#>
#Requires -Version 7.4
[CmdletBinding(SupportsShouldProcess)]
param(
    # The package becomes Guilda.Local.<Name>: a capital letter, then letters and digits.
    [Parameter(Mandatory)][ValidatePattern('^[A-Z][A-Za-z0-9]{1,39}$')][string]$Name,
    [ValidatePattern('^[a-z0-9][a-z0-9-]{0,31}$')][string[]]$Includes = @('standard'),
    # A 'winget export' JSON file made earlier; by default this script runs winget export itself.
    [string]$WinGetExport,
    [string]$OutDirectory = (Join-Path $HOME 'guildaos-local'),
    [ValidateLength(1, 500)][string]$Description,
    # Replace a package folder that already exists.
    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Guilda.LocalPackage.psm1') -Force

$package = "Guilda.Local.$Name"
$folder = Join-Path $OutDirectory $package
if ((Test-Path -LiteralPath $folder) -and -not $Force) { throw "$folder already exists: choose another -Name, or add -Force to replace it." }
if (-not $Description) { $Description = "Applications of $env:COMPUTERNAME on top of $($Includes -join ', '), exported $((Get-Date).ToString('yyyy-MM-dd'))." }

$tempExport = $null
if (-not $WinGetExport) {
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { throw 'winget is not available: install App Installer from the Microsoft Store, or pass -WinGetExport.' }
    $tempExport = Join-Path ([IO.Path]::GetTempPath()) "guilda-winget-export-$([guid]::NewGuid().ToString('N')).json"
    & winget export --output $tempExport --source winget --accept-source-agreements --disable-interactivity | Out-Null
    if (-not (Test-Path -LiteralPath $tempExport)) { throw "winget export wrote nothing (exit code $LASTEXITCODE)." }
    $WinGetExport = $tempExport
}
try {
    $ids = @(Get-GuildaWinGetExportId -Path $WinGetExport)
} finally {
    if ($tempExport) { Remove-Item -LiteralPath $tempExport -Force -ErrorAction SilentlyContinue }
}
$text = ConvertTo-GuildaMachinePackageText -Name $package -PackageId $ids -Includes $Includes -Description $Description
$added = ([regex]::Matches($text, "Type = 'WinGetPackage'")).Count

if (-not $PSCmdlet.ShouldProcess($folder, "Write a local package with $added application(s) on top of $($Includes -join ', ')")) {
    Write-Host $text
    return
}
if (Test-Path -LiteralPath $folder) { Remove-Item -LiteralPath $folder -Recurse -Force }
$null = New-Item -ItemType Directory -Path $folder -Force
Set-Content -LiteralPath (Join-Path $folder 'package.psd1') -Value $text -Encoding utf8 -NoNewline
@"
# $package

$Description

Made by Export-GuildaMachineProfile.ps1. It installs the shipped profile(s) $($Includes -join ', ') and $added
application(s) from the winget community source. It holds no settings, files, keys or accounts.

Apply it on another PC, in an elevated PowerShell 7, first with -WhatIf:

    .\provisioning\Invoke-GuildaProvision.ps1 -LocalPackage $package -LocalRoot <folder that holds this one> -WhatIf
"@ | Set-Content -LiteralPath (Join-Path $folder 'README.md') -Encoding utf8

$report = Test-GuildaLocalPackage -Path $folder -Analyzer Skip
if (-not $report.Ok) { throw "The exported package does not pass the checks: $($report.Problems -join '; ')" }
[pscustomobject]@{ Package = $package; Path = $folder; Includes = $Includes; Applications = $added }
