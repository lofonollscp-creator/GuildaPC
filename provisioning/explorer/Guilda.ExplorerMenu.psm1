# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
    Pure helpers for the "Ask Guilda" Explorer menu package (ADR-0015).
.DESCRIPTION
    Nothing here changes the system; Install-GuildaExplorerMenu.ps1 applies what these functions return, so
    the values that matter (identity, certificate subject, VM guard, manifest) are unit-tested on any OS.
#>
#Requires -Version 7.4
Set-StrictMode -Version Latest

$script:PackageName = 'GuildaOS.ExplorerMenu'
$script:Clsid = 'EBF262F5-8FFE-4004-89BA-B20D81DD5879'
# The manifest's Publisher must equal the signing certificate's subject.
$script:TestSubject = 'CN=GuildaOS Test Signing (VM only)'
# Marks the certificates this script creates, so -Uninstall removes those and nothing else.
$script:TestMarker = 'GuildaOS test signing, VM only (Install-GuildaExplorerMenu.ps1 -Uninstall removes it)'
$script:RequiredFiles = @('GuildaShell.exe', 'guilda_explorer.dll', 'guilda.ico')

function Get-GuildaExplorerMenuPackageName { $script:PackageName }

function Get-GuildaExplorerMenuClsid { $script:Clsid }

function Get-GuildaTestCertSubject { $script:TestSubject }

function Get-GuildaTestCertMarker { $script:TestMarker }

function Get-GuildaExplorerMenuRequiredFile {
    <# .SYNOPSIS The files the install folder (-ExternalLocation) must hold. #>
    [OutputType([string[]])]
    param()
    , @($script:RequiredFiles)
}

function ConvertTo-GuildaPackageVersion {
    <#
    .SYNOPSIS
        A package version (four parts, each 0-65535) from a product version such as 0.8.0 or 1.0.0-rc.1.
    .DESCRIPTION
        Package versions have no pre-release label, so '-rc.1' is dropped: 1.0.0-rc.1 becomes 1.0.0.0.
    #>
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Version)
    $Version = $Version -replace '-(alpha|beta|rc)\.\d+$', ''
    if ($Version -notmatch '^\d+(\.\d+){1,3}$') { throw "Not a version: $Version" }
    $parts = @($Version.Split('.') | ForEach-Object { [int]$_ })
    while ($parts.Count -lt 4) { $parts += 0 }
    if ($parts | Where-Object { $_ -gt 65535 }) { throw "Version parts must be at most 65535: $Version" }
    $parts -join '.'
}

function New-GuildaExplorerMenuManifest {
    <#
    .SYNOPSIS
        The package manifest: the template with the publisher and version filled in.
    .PARAMETER Template
        The text of src/guilda-ui/explorer/package/AppxManifest.xml.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Pure function: builds and returns a string, changes nothing.')]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Template,
        [Parameter(Mandatory)][string]$Publisher,
        [Parameter(Mandatory)][string]$Version
    )
    if ($Publisher -notmatch '^CN=[^<>&"]+$') { throw "Publisher must be a certificate subject (CN=...) without XML characters: $Publisher" }
    if ($Template -notmatch [regex]::Escape("{$script:Clsid}")) { throw "The template does not register the class {$script:Clsid}." }
    $text = $Template.Replace('{{PUBLISHER}}', $Publisher).Replace('{{VERSION}}', (ConvertTo-GuildaPackageVersion -Version $Version))
    if ($text.Contains('{{')) { throw 'The template has a placeholder this function does not fill.' }
    $null = [xml]$text # must still be XML
    $text
}

function Test-GuildaVirtualMachine {
    <#
    .SYNOPSIS
        True for the test VMs GuildaOS uses (Hyper-V, QEMU/KVM) and other common hypervisors, from
        Win32_ComputerSystem's Manufacturer and Model. Physical PCs (even with VBS, whose hypervisor is
        present on bare metal too) are false.
    #>
    [OutputType([bool])]
    param(
        [AllowEmptyString()][string]$Manufacturer = '',
        [AllowEmptyString()][string]$Model = ''
    )
    $text = "$Manufacturer | $Model"
    $text -match '(?i)\bVirtual Machine\b|\bQEMU\b|\bKVM\b|VMware|VirtualBox|innotek|Parallels|\bXen\b|Bochs'
}

function Find-GuildaWindowsSdkTool {
    <#
    .SYNOPSIS
        The newest Windows SDK copy of a tool (makeappx.exe, signtool.exe), or $null.
    .PARAMETER KitsBin
        The SDK's bin folder, normally "${env:ProgramFiles(x86)}\Windows Kits\10\bin".
    #>
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$KitsBin,
        [string]$Architecture = 'x64'
    )
    if (-not (Test-Path -LiteralPath $KitsBin)) { return $null }
    $found = Get-ChildItem -LiteralPath $KitsBin -Directory |
        Where-Object { $_.Name -match '^10\.\d+\.\d+\.\d+$' } |
        Sort-Object { [version]$_.Name } -Descending |
        ForEach-Object { Join-Path $_.FullName $Architecture $Name } |
        Where-Object { Test-Path -LiteralPath $_ } |
        Select-Object -First 1
    $found
}

Export-ModuleMember -Function *-Guilda*
