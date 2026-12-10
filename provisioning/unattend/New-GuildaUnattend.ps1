# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
    Writes an autounattend.xml for an unattended Windows 11 install (es-ES by default).
.DESCRIPTION
    Asks for the local account password (never pass it on the command line). The output contains
    the password Base64-encoded, which is NOT encryption: keep the file local (out/ is git-ignored)
    and delete it after the installation.

    Use it in a VM: put autounattend.xml at the root of a second ISO/USB or of the install USB.
    With -DiskMode WipeDisk0 the first disk is erased; use that only in VMs.
.EXAMPLE
    .\provisioning\unattend\New-GuildaUnattend.ps1 -UserName guilda -ImageName 'Windows 11 Enterprise Evaluation' -DiskMode WipeDisk0 -ConfirmWipeDisk0
.EXAMPLE
    .\provisioning\unattend\New-GuildaUnattend.ps1 -UserName guilda -ImageName 'Windows 11 Pro'
#>
#Requires -Version 7.4
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$UserName,
    [string]$DisplayName,
    [ValidateSet('es-ES', 'ca-ES', 'en-US')][string]$UILanguage = 'es-ES',
    [string]$ImageName = '',
    [string]$ComputerName = 'GUILDAOS',
    [ValidateSet('Interactive', 'WipeDisk0')][string]$DiskMode = 'Interactive',
    [switch]$ConfirmWipeDisk0,
    [bool]$ForcePasswordChange = $true,
    [string]$OutputPath = (Join-Path $PSScriptRoot '../../out/autounattend.xml')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Guilda.Unattend.psm1') -Force

$pw1 = Read-Host -AsSecureString "Password for local account '$UserName' (min. 8 characters)"
$pw2 = Read-Host -AsSecureString 'Repeat the password'
if ([Net.NetworkCredential]::new('', $pw1).Password -cne [Net.NetworkCredential]::new('', $pw2).Password) { throw 'Passwords do not match.' }

$xml = New-GuildaUnattendXml -UILanguage $UILanguage -ImageName $ImageName -UserName $UserName -DisplayName $DisplayName `
    -Password $pw1 -ComputerName $ComputerName -DiskMode $DiskMode -ConfirmWipeDisk0:$ConfirmWipeDisk0 -ForcePasswordChange:$ForcePasswordChange

if ($PSCmdlet.ShouldProcess($OutputPath, 'Write autounattend.xml')) {
    $dir = Split-Path -Parent $OutputPath
    if (-not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Path $dir -Force }
    [IO.File]::WriteAllText((Resolve-Path -LiteralPath $dir).ProviderPath + [IO.Path]::DirectorySeparatorChar + (Split-Path -Leaf $OutputPath), $xml, [Text.UTF8Encoding]::new($false))
    Write-Warning "$OutputPath contains the account password (Base64, not encrypted). Delete it after installing."
    if ($DiskMode -eq 'WipeDisk0') { Write-Warning 'This file ERASES disk 0 without asking. Use it only in a VM.' }
}
