# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
    Adds or removes "Ask Guilda" in the Windows 11 File Explorer menu, in a TEST VM ONLY (W6b, ADR-0015).
.DESCRIPTION
    The menu comes from a sparse package (package with external location) that must be signed. Until release
    signing (W10) this script signs it with a self-signed test certificate made on the VM itself:
      1. refuses to run outside a virtual machine;
      2. creates the test certificate in CurrentUser\My (non-exportable private key) and trusts it in
         LocalMachine\TrustedPeople (needs an elevated PowerShell);
      3. fills the package manifest, packs it with MakeAppx and signs it with SignTool (Windows SDK);
      4. registers it with Add-AppxPackage -ExternalLocation -InstallPath.
    -InstallPath is the GuildaOS program folder: GuildaShell.exe, guilda_explorer.dll and guilda.ico.
    -Uninstall removes the package and both copies of the test certificate (only the ones this script made).
    Nothing is committed or published: the certificate and the .msix exist only on the VM.
.EXAMPLE
    .\provisioning\explorer\Install-GuildaExplorerMenu.ps1 -InstallPath 'C:\Program Files\GuildaOS\shell' -WhatIf
.EXAMPLE
    .\provisioning\explorer\Install-GuildaExplorerMenu.ps1 -Uninstall
#>
#Requires -Version 7.4
[CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'Install')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Install')][string]$InstallPath,
    # The Windows SDK's bin folder; default: %ProgramFiles(x86)%\Windows Kits\10\bin.
    [Parameter(ParameterSetName = 'Install')][string]$KitsBin = '',
    [Parameter(Mandatory, ParameterSetName = 'Uninstall')][switch]$Uninstall
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Guilda.ExplorerMenu.psm1') -Force
Import-Module (Join-Path $PSScriptRoot '../../tools/common/Guilda.Common.psm1') -Force

if (-not $IsWindows) { throw 'The Explorer menu is a Windows feature: run this on Windows (in a VM).' }
$system = Get-CimInstance -ClassName Win32_ComputerSystem
if (-not (Test-GuildaVirtualMachine -Manufacturer $system.Manufacturer -Model $system.Model)) {
    throw "This signs with a self-signed test certificate and runs in a test VM only ($($system.Manufacturer) $($system.Model) is not one). Release signing comes in W10."
}
$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Run this from an elevated PowerShell: the test certificate is trusted in LocalMachine\TrustedPeople.'
}

$name = Get-GuildaExplorerMenuPackageName
$subject = Get-GuildaTestCertSubject
$marker = Get-GuildaTestCertMarker

function Get-OurCertificate {
    param([string]$Store)
    @(Get-ChildItem -Path $Store -ErrorAction SilentlyContinue | Where-Object { $_.Subject -eq $subject -and $_.FriendlyName -eq $marker })
}

function Remove-OurPackage {
    [CmdletBinding(SupportsShouldProcess)]
    param()
    foreach ($package in @(Get-AppxPackage -Name $name)) {
        if ($PSCmdlet.ShouldProcess($package.PackageFullName, 'Remove the package')) {
            Remove-AppxPackage -Package $package.PackageFullName
            Write-GuildaLog -Component explorer -Message "Removed $($package.PackageFullName)"
        }
    }
}

if ($Uninstall) {
    Remove-OurPackage
    foreach ($store in 'Cert:\LocalMachine\TrustedPeople', 'Cert:\CurrentUser\My') {
        foreach ($cert in Get-OurCertificate -Store $store) {
            if ($PSCmdlet.ShouldProcess("$store\$($cert.Thumbprint)", 'Delete the test certificate')) {
                Remove-Item -LiteralPath "$store\$($cert.Thumbprint)" -DeleteKey:($store -like '*\My')
            }
        }
    }
    return
}

# Inputs
$install = (Resolve-Path -LiteralPath $InstallPath).ProviderPath
$missing = @(Get-GuildaExplorerMenuRequiredFile | Where-Object { -not (Test-Path -LiteralPath (Join-Path $install $_)) })
if ($missing) { throw "$install lacks $($missing -join ', ') (build the shell and src/guilda-ui/explorer first)." }
if (-not $KitsBin) { $KitsBin = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\bin' }
$tools = @{}
foreach ($tool in 'makeappx.exe', 'signtool.exe') {
    $tools[$tool] = Find-GuildaWindowsSdkTool -Name $tool -KitsBin $KitsBin
    if (-not $tools[$tool]) { throw "$tool not found under ${KitsBin}: install the Windows 11 SDK." }
}
$packageDir = Join-Path $PSScriptRoot '../../src/guilda-ui/explorer/package'
$props = [xml](Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot '../../src/guilda-ui/winui/Directory.Build.props'))
$version = (Select-Xml -Xml $props -XPath '//Version' | Select-Object -First 1).Node.InnerText
$manifest = New-GuildaExplorerMenuManifest -Template (Get-Content -Raw -LiteralPath (Join-Path $packageDir 'AppxManifest.xml')) `
    -Publisher $subject -Version $version

# 1. Test certificate (made here, private key not exportable), trusted on this machine only
$cert = Get-OurCertificate -Store 'Cert:\CurrentUser\My' | Where-Object { $_.NotAfter -gt (Get-Date).AddDays(7) } | Select-Object -First 1
if (-not $cert -and $PSCmdlet.ShouldProcess($subject, 'Create a self-signed code-signing certificate in CurrentUser\My')) {
    $cert = New-SelfSignedCertificate -Type Custom -Subject $subject -FriendlyName $marker -KeyUsage DigitalSignature `
        -KeyExportPolicy NonExportable -CertStoreLocation 'Cert:\CurrentUser\My' -NotAfter (Get-Date).AddMonths(6) `
        -TextExtension @('2.5.29.37={text}1.3.6.1.5.5.7.3.3', '2.5.29.19={text}')
}
if ($cert -and -not (Test-Path -LiteralPath "Cert:\LocalMachine\TrustedPeople\$($cert.Thumbprint)") -and
    $PSCmdlet.ShouldProcess("Cert:\LocalMachine\TrustedPeople\$($cert.Thumbprint)", 'Trust the test certificate')) {
    $cer = Join-Path ([IO.Path]::GetTempPath()) "guilda-test-$($cert.Thumbprint).cer"
    try {
        $null = Export-Certificate -Cert $cert -FilePath $cer -Type CERT
        $trusted = Import-Certificate -FilePath $cer -CertStoreLocation 'Cert:\LocalMachine\TrustedPeople'
        $trusted.FriendlyName = $marker
    } finally { Remove-Item -LiteralPath $cer -Force -ErrorAction SilentlyContinue }
}

# 2. Pack, sign and register
if ($PSCmdlet.ShouldProcess($name, "Pack, sign and register with external location $install")) {
    $work = Join-Path ([IO.Path]::GetTempPath()) "guilda-explorer-$([guid]::NewGuid().ToString('N'))"
    try {
        $content = Join-Path $work 'content'
        $null = New-Item -ItemType Directory -Path $content -Force
        Set-Content -LiteralPath (Join-Path $content 'AppxManifest.xml') -Value $manifest -Encoding utf8NoBOM
        Copy-Item -LiteralPath (Join-Path $packageDir 'Assets') -Destination $content -Recurse
        $msix = Join-Path $work "$name.msix"
        & $tools['makeappx.exe'] pack /o /d $content /nv /p $msix
        if ($LASTEXITCODE -ne 0) { throw "MakeAppx failed ($LASTEXITCODE)." }
        & $tools['signtool.exe'] sign /fd SHA256 /sha1 $cert.Thumbprint /s My $msix
        if ($LASTEXITCODE -ne 0) { throw "SignTool failed ($LASTEXITCODE)." }
        Remove-OurPackage
        Add-AppxPackage -Path $msix -ExternalLocation $install
        Write-GuildaLog -Component explorer -Message "Registered $name" -Data @{ external = $install; certificate = $cert.Thumbprint }
    } finally { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
}
