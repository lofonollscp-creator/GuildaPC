# SPDX-License-Identifier: GPL-3.0-or-later
# GuildaOS provisioning engine (milestone W1, ADR-0009).
#
# A profile is a list of declarative settings. For each one the engine reads the current state,
# compares it with the desired state and, in Apply mode, records the previous state in a run
# journal before changing anything. Every run can be undone from its journal (except settings
# that are irreversible by nature, e.g. removing an Appx package, which are reported as such).
#
# Setting types: Registry, AppxPackage, OptionalFeature, File, LanguagePack (W1) and
# WinGetPackage, OfficeC2R, WslDistribution (W2, ADR-0010). Any setting can be Optional = $true:
# it is skipped unless selected with -IncludeOptional.
# Registry settings with Hive = 'User' are applied to the current user and to the Default user
# profile hive (C:\Users\Default\NTUSER.DAT), so that new accounts inherit them.

#Requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot '../../../tools/common/Guilda.Common.psm1') -Force

$script:Component = 'provision'
$script:DefaultHiveMount = 'GuildaDefaultUser'
$script:IdPattern = '^[a-z0-9][a-z0-9.-]{1,79}$'
$script:SupportedTypes = 'Registry', 'AppxPackage', 'OptionalFeature', 'File', 'LanguagePack', 'WinGetPackage', 'OfficeC2R', 'WslDistribution', 'PowerShellModule'
$script:OfficeProducts = 'O365ProPlusRetail', 'O365BusinessRetail', 'O365HomePremRetail'
$script:OfficeChannels = 'Current', 'MonthlyEnterprise', 'SemiAnnual'
$script:OfficeApps = 'Access', 'Bing', 'Excel', 'Groove', 'Lync', 'OneDrive', 'OneNote', 'Outlook', 'OutlookForWindows', 'PowerPoint', 'Publisher', 'Teams', 'Word'
# Office Deployment Tool bootstrapper: Microsoft's stable CDN URL; the file must carry a valid
# Microsoft Authenticode signature before it runs (no hash pin: Microsoft replaces it in place).
$script:OfficeSetupUrl = 'https://officecdn.microsoft.com/pr/wsus/setup.exe'
$script:SupportedKinds = 'DWord', 'QWord', 'String', 'ExpandString'
$script:Editions = 'Home', 'Pro', 'Enterprise', 'Education'

# =================================================================================================
# Platform backends (thin wrappers over Windows APIs; mocked in tests)
# =================================================================================================

function Get-GuildaWindowsEdition {
    <# Returns the edition family: Home, Pro, Enterprise or Education. #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    $id = (Get-ItemProperty -Path 'Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -Name EditionID).EditionID
    ConvertTo-GuildaEditionFamily -EditionId $id
}

function ConvertTo-GuildaEditionFamily {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$EditionId)
    switch -Regex ($EditionId) {
        '^Professional' { return 'Pro' }
        '^(Enterprise|IoTEnterprise|ServerRdsh)' { return 'Enterprise' }
        '^Education' { return 'Education' }
        '^Core' { return 'Home' }
        default { throw "Unknown Windows EditionID '$EditionId'." }
    }
}

function Get-GuildaRegistryBaseKey {
    param([Parameter(Mandatory)][ValidateSet('HKLM', 'HKCU', 'HKDU')][string]$Root, [Parameter(Mandatory)][string]$Path)
    switch ($Root) {
        'HKLM' { [pscustomobject]@{ Base = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', 'Registry64'); SubPath = $Path } }
        'HKCU' { [pscustomobject]@{ Base = [Microsoft.Win32.RegistryKey]::OpenBaseKey('CurrentUser', 'Registry64'); SubPath = $Path } }
        'HKDU' { [pscustomobject]@{ Base = [Microsoft.Win32.RegistryKey]::OpenBaseKey('Users', 'Registry64'); SubPath = "$script:DefaultHiveMount\$Path" } }
    }
}

function Get-GuildaRegistryValue {
    <# Returns @{ Exists; Kind; Value } for one registry value. Root: HKLM, HKCU or HKDU (Default user hive). #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Name)
    $k = Get-GuildaRegistryBaseKey -Root $Root -Path $Path
    try {
        $key = $k.Base.OpenSubKey($k.SubPath, $false)
        if ($null -eq $key -or $key.GetValueNames() -notcontains $Name) {
            return [pscustomobject]@{ Exists = $false; Kind = $null; Value = $null }
        }
        try {
            $kind = $key.GetValueKind($Name).ToString()
            $value = $key.GetValue($Name, $null, 'DoNotExpandEnvironmentNames')
            return [pscustomobject]@{ Exists = $true; Kind = $kind; Value = $value }
        } finally { $key.Dispose() }
    } finally { $k.Base.Dispose() }
}

function Set-GuildaRegistryValue {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][ValidateSet('DWord', 'QWord', 'String', 'ExpandString', 'MultiString', 'Binary')][string]$Kind,
        [Parameter(Mandatory)][AllowEmptyString()][AllowEmptyCollection()]$Value)
    if (-not $PSCmdlet.ShouldProcess("$Root\$Path\$Name", "Set $Kind = $Value")) { return }
    $k = Get-GuildaRegistryBaseKey -Root $Root -Path $Path
    try {
        $key = $k.Base.CreateSubKey($k.SubPath, $true)
        try {
            $typed = switch ($Kind) {
                'DWord' { [int][long]$Value }
                'QWord' { [long]$Value }
                'MultiString' { [string[]]@($Value) }
                'Binary' { [byte[]]@($Value) }
                default { [string]$Value }
            }
            $key.SetValue($Name, $typed, [Microsoft.Win32.RegistryValueKind]$Kind)
        } finally { $key.Dispose() }
    } finally { $k.Base.Dispose() }
}

function Remove-GuildaRegistryValue {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Name)
    if (-not $PSCmdlet.ShouldProcess("$Root\$Path\$Name", 'Remove value')) { return }
    $k = Get-GuildaRegistryBaseKey -Root $Root -Path $Path
    try {
        $key = $k.Base.OpenSubKey($k.SubPath, $true)
        if ($key) { try { $key.DeleteValue($Name, $false) } finally { $key.Dispose() } }
    } finally { $k.Base.Dispose() }
}

function Export-GuildaRegistryKey {
    <# Best-effort reg.exe export of a key (extra safety net next to the journal). #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$File)
    $native = switch ($Root) { 'HKLM' { 'HKLM' } 'HKCU' { 'HKCU' } 'HKDU' { "HKU\$script:DefaultHiveMount" } }
    $null = & reg.exe export "$native\$Path" $File /y 2>&1
    return ($LASTEXITCODE -eq 0)
}

function Mount-GuildaDefaultUserHive {
    [CmdletBinding()]
    param([string]$HivePath = (Join-Path $env:SystemDrive 'Users\Default\NTUSER.DAT'))
    if (-not (Test-Path -LiteralPath $HivePath)) { throw "Default user hive not found: $HivePath" }
    $out = & reg.exe load "HKU\$script:DefaultHiveMount" $HivePath 2>&1
    if ($LASTEXITCODE -ne 0) { throw "reg load failed: $out" }
}

function Dismount-GuildaDefaultUserHive {
    [CmdletBinding()]
    param()
    for ($i = 1; $i -le 5; $i++) {
        [GC]::Collect(); [GC]::WaitForPendingFinalizers()
        $null = & reg.exe unload "HKU\$script:DefaultHiveMount" 2>&1
        if ($LASTEXITCODE -eq 0) { return }
        Start-Sleep -Milliseconds (200 * $i)
    }
    Write-GuildaLog -Level Warning -Component $script:Component -Message "Could not unload HKU\$script:DefaultHiveMount; it will be released at reboot."
}

function Get-GuildaAppxState {
    <# Returns @{ Installed = [bool]; Provisioned = [bool] } for a package name (e.g. Microsoft.BingNews). #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name)
    [pscustomobject]@{
        Installed   = [bool](Get-AppxPackage -AllUsers -Name $Name -ErrorAction SilentlyContinue)
        Provisioned = [bool](Get-AppxProvisionedPackage -Online | Where-Object DisplayName -EQ $Name)
    }
}

function Remove-GuildaAppx {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$Name)
    if (-not $PSCmdlet.ShouldProcess($Name, 'Remove Appx package (all users) and its provisioning')) { return }
    Get-AppxProvisionedPackage -Online | Where-Object DisplayName -EQ $Name |
        ForEach-Object { $null = Remove-AppxProvisionedPackage -Online -PackageName $_.PackageName }
    Get-AppxPackage -AllUsers -Name $Name -ErrorAction SilentlyContinue |
        ForEach-Object { Remove-AppxPackage -Package $_.PackageFullName -AllUsers }
}

function Get-GuildaOptionalFeatureState {
    <# Returns 'Enabled', 'Disabled' or 'Absent' (feature not on this build). #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$FeatureName)
    $f = Get-WindowsOptionalFeature -Online -FeatureName $FeatureName -ErrorAction SilentlyContinue
    if (-not $f) { return 'Absent' }
    switch -Regex ($f.State.ToString()) {
        '^Enabled' { 'Enabled' }
        default { 'Disabled' }
    }
}

function Set-GuildaOptionalFeatureState {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$FeatureName, [Parameter(Mandatory)][ValidateSet('Enabled', 'Disabled')][string]$State)
    if (-not $PSCmdlet.ShouldProcess($FeatureName, "Set optional feature $State")) { return }
    if ($State -eq 'Enabled') { $null = Enable-WindowsOptionalFeature -Online -FeatureName $FeatureName -NoRestart -All }
    else { $null = Disable-WindowsOptionalFeature -Online -FeatureName $FeatureName -NoRestart }
}

function Test-GuildaLanguageInstalled {
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Language)
    [bool](Get-InstalledLanguage -Language $Language -ErrorAction SilentlyContinue)
}

function Set-GuildaLanguagePack {
    <# Installs or removes a language pack (LanguagePackManagement module, downloads from Windows Update). #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$Language, [Parameter(Mandatory)][ValidateSet('Present', 'Absent')][string]$State)
    if (-not $PSCmdlet.ShouldProcess($Language, "Language pack $State")) { return }
    if ($State -eq 'Present') { $null = Install-Language -Language $Language }
    else { $null = Uninstall-Language -Language $Language }
}

function New-GuildaRestorePoint {
    <#
    .SYNOPSIS
        Creates a System Restore point through CIM (Checkpoint-Computer does not exist in PowerShell 7).
    .NOTES
        Windows creates at most one restore point per 24 h by default
        (SystemRestorePointCreationFrequency); a call inside that window succeeds without creating one.
        System Protection must be enabled on the system drive.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$Description)
    if (-not $PSCmdlet.ShouldProcess($env:SystemDrive, "Create restore point '$Description'")) { return $false }
    $r = Invoke-CimMethod -Namespace 'root/default' -ClassName SystemRestore -MethodName CreateRestorePoint `
        -Arguments @{ Description = $Description; RestorePointType = [uint32]12; EventType = [uint32]100 }
    return ($r.ReturnValue -eq 0)
}

function Update-GuildaDesktopWallpaper {
    <# Asks Explorer to reload the current user's wallpaper from the registry. #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$Path)
    if (-not $PSCmdlet.ShouldProcess($Path, 'Apply desktop wallpaper')) { return }
    if (-not ('GuildaOS.NativeMethods' -as [type])) {
        Add-Type -Namespace GuildaOS -Name NativeMethods -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode, SetLastError = true)]
public static extern bool SystemParametersInfo(uint uiAction, uint uiParam, string pvParam, uint fWinIni);
'@
    }
    # SPI_SETDESKWALLPAPER = 0x14; SPIF_UPDATEINIFILE | SPIF_SENDCHANGE = 0x3
    $null = [GuildaOS.NativeMethods]::SystemParametersInfo(0x14, 0, $Path, 0x3)
}

# ---- WinGet (Microsoft.WinGet.Client module: typed results instead of parsing winget.exe text) ----

function Get-GuildaWinGetPackageState {
    <# Returns @{ Installed = [bool]; Version = [string] } for an exact package Id from a source. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$PackageId, [Parameter(Mandatory)][string]$Source)
    $pkg = Get-WinGetPackage -Id $PackageId -MatchOption Equals -Source $Source -ErrorAction SilentlyContinue |
        Where-Object { $_.Id -eq $PackageId } | Select-Object -First 1
    if (-not $pkg) { return [pscustomobject]@{ Installed = $false; Version = $null } }
    [pscustomobject]@{ Installed = $true; Version = [string]$pkg.InstalledVersion }
}

function ConvertTo-GuildaWinGetScope {
    param([string]$Scope)
    switch ($Scope) { 'Machine' { 'System' } 'User' { 'User' } default { $null } }
}

function Install-GuildaWinGetPackage {
    <# Installs one package silently. Throws with winget's status when the install fails. #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$PackageId, [Parameter(Mandatory)][string]$Source,
        [string]$Scope = 'Machine', [string]$Version, [string]$Custom)
    if (-not $PSCmdlet.ShouldProcess("$Source/$PackageId", 'winget install')) { return }
    $p = @{ Id = $PackageId; MatchOption = 'Equals'; Source = $Source; Mode = 'Silent' }
    $s = ConvertTo-GuildaWinGetScope -Scope $Scope
    if ($s) { $p.Scope = $s }
    if ($Version) { $p.Version = $Version }
    if ($Custom) { $p.Custom = $Custom }
    $r = Install-WinGetPackage @p
    if ("$($r.Status)" -ne 'Ok') { throw "winget install $PackageId failed: status $($r.Status), code $($r.InstallerErrorCode) $($r.ExtendedErrorCode)" }
    [bool]$r.RebootRequired
}

function Uninstall-GuildaWinGetPackage {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$PackageId, [Parameter(Mandatory)][string]$Source)
    if (-not $PSCmdlet.ShouldProcess("$Source/$PackageId", 'winget uninstall')) { return }
    $r = Uninstall-WinGetPackage -Id $PackageId -MatchOption Equals -Source $Source -Mode Silent
    if ("$($r.Status)" -ne 'Ok') { throw "winget uninstall $PackageId failed: status $($r.Status), code $($r.UninstallerErrorCode) $($r.ExtendedErrorCode)" }
}

# ---- Microsoft 365 Apps (Click-to-Run through the Office Deployment Tool) ----------------------

function Get-GuildaOfficeState {
    <# Returns @{ ProductIds = [string[]]; Version; Channel } from the Click-to-Run configuration key. #>
    [CmdletBinding()]
    param()
    $path = 'SOFTWARE\Microsoft\Office\ClickToRun\Configuration'
    $ids = Get-GuildaRegistryValue -Root HKLM -Path $path -Name 'ProductReleaseIds'
    $ver = Get-GuildaRegistryValue -Root HKLM -Path $path -Name 'VersionToReport'
    $cdn = Get-GuildaRegistryValue -Root HKLM -Path $path -Name 'CDNBaseUrl'
    [pscustomobject]@{
        ProductIds = [string[]]@(if ($ids.Exists) { "$($ids.Value)" -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ } })
        Version    = if ($ver.Exists) { [string]$ver.Value } else { $null }
        Channel    = if ($cdn.Exists) { [string]$cdn.Value } else { $null }
    }
}

function Get-GuildaOfficeConfigurationXml {
    <#
    .SYNOPSIS
        Builds an Office Deployment Tool configuration XML (install or removal) from validated values.
    .DESCRIPTION
        Install: 64-bit, the given channel, languages (the first one is the primary language),
        excluded apps, updates from the Office CDN, silent display, previous MSI Office removed.
        No product key and no activation settings: the user signs in with their own licence.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][ValidateScript({ $_ -in $script:OfficeProducts })][string]$ProductId,
        [Parameter(Mandatory)][string[]]$Languages,
        [ValidateScript({ $_ -in $script:OfficeChannels })][string]$Channel = 'Current',
        [string[]]$ExcludeApps = @(),
        [switch]$Remove
    )
    $esc = { param($v) [Security.SecurityElement]::Escape([string]$v) }
    $sb = [Text.StringBuilder]::new()
    $null = $sb.AppendLine('<Configuration>')
    if ($Remove) {
        $null = $sb.AppendLine('  <Remove>')
        $null = $sb.AppendLine("    <Product ID=`"$(& $esc $ProductId)`">")
        foreach ($l in $Languages) { $null = $sb.AppendLine("      <Language ID=`"$(& $esc $l)`" />") }
        $null = $sb.AppendLine('    </Product>')
        $null = $sb.AppendLine('  </Remove>')
    } else {
        $null = $sb.AppendLine("  <Add OfficeClientEdition=`"64`" Channel=`"$(& $esc $Channel)`">")
        $null = $sb.AppendLine("    <Product ID=`"$(& $esc $ProductId)`">")
        foreach ($l in $Languages) { $null = $sb.AppendLine("      <Language ID=`"$(& $esc $l)`" />") }
        foreach ($a in $ExcludeApps) { $null = $sb.AppendLine("      <ExcludeApp ID=`"$(& $esc $a)`" />") }
        $null = $sb.AppendLine('    </Product>')
        $null = $sb.AppendLine('  </Add>')
        $null = $sb.AppendLine("  <Updates Enabled=`"TRUE`" Channel=`"$(& $esc $Channel)`" />")
        $null = $sb.AppendLine('  <RemoveMSI />')
        $null = $sb.AppendLine('  <Property Name="FORCEAPPSHUTDOWN" Value="FALSE" />')
    }
    $null = $sb.AppendLine('  <Display Level="None" AcceptEULA="TRUE" />')
    $null = $sb.Append('</Configuration>')
    $sb.ToString()
}

function Get-GuildaOfficeSetup {
    <# Downloads the ODT bootstrapper to <Directory>\setup.exe and checks its Microsoft signature. #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Directory)
    $exe = Join-Path $Directory 'setup.exe'
    if (-not $PSCmdlet.ShouldProcess($exe, "Download $script:OfficeSetupUrl")) { return $exe }
    if (-not (Test-Path -LiteralPath $Directory)) { $null = New-Item -ItemType Directory -Path $Directory -Force }
    Invoke-WebRequest -Uri $script:OfficeSetupUrl -OutFile $exe -UseBasicParsing
    $sig = Get-AuthenticodeSignature -LiteralPath $exe
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') {
        Remove-Item -LiteralPath $exe -Force
        throw "Office setup.exe signature check failed ($($sig.Status), $($sig.SignerCertificate.Subject))."
    }
    $exe
}

function Invoke-GuildaOfficeSetup {
    <# Runs setup.exe /configure <xml> and waits. Exit code 0 means success. #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$SetupPath, [Parameter(Mandatory)][string]$ConfigurationPath)
    if (-not $PSCmdlet.ShouldProcess($ConfigurationPath, 'Office setup /configure')) { return }
    $p = Start-Process -FilePath $SetupPath -ArgumentList '/configure', "`"$ConfigurationPath`"" -Wait -PassThru -WindowStyle Hidden
    if ($p.ExitCode -ne 0) { throw "Office setup exited with code $($p.ExitCode) (logs: %TEMP%\<computer>-*.log)." }
}

# ---- WSL distributions ------------------------------------------------------------------------

function Get-GuildaWslDistribution {
    <# Returns the names of the registered WSL distributions (empty when WSL is not installed). #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param()
    $wsl = Get-Command wsl.exe -ErrorAction SilentlyContinue
    if (-not $wsl) { return @() }
    $old = $env:WSL_UTF8
    try {
        $env:WSL_UTF8 = '1'   # otherwise wsl.exe prints UTF-16
        $out = & $wsl.Source --list --quiet 2>$null
        if ($LASTEXITCODE -ne 0) { return @() }
        @($out | ForEach-Object { "$_".Trim([char]0, ' ', "`r") } | Where-Object { $_ })
    } finally { $env:WSL_UTF8 = $old }
}

function Install-GuildaWslDistribution {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$Distribution)
    if (-not $PSCmdlet.ShouldProcess($Distribution, 'wsl --install --no-launch')) { return }
    $out = & wsl.exe --install --distribution $Distribution --no-launch 2>&1
    if ($LASTEXITCODE -ne 0) { throw "wsl --install $Distribution failed ($LASTEXITCODE): $out" }
}

# =================================================================================================
# Profiles
# =================================================================================================

function Expand-GuildaToken {
    <# Replaces {GuildaData} and {ProvisioningRoot} in strings. #>
    [CmdletBinding()]
    param([AllowNull()]$Value, [Parameter(Mandatory)][hashtable]$Tokens)
    if ($Value -isnot [string]) { return $Value }
    $out = $Value
    foreach ($k in $Tokens.Keys) { $out = $out.Replace("{$k}", $Tokens[$k]) }
    $out
}

function Test-GuildaSettingDefinition {
    <# Throws a descriptive error when a setting definition is invalid. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Setting, [string]$Source = 'profile')

    $id = $Setting['Id']
    if (-not $id -or $id -notmatch $script:IdPattern) { throw "${Source}: invalid or missing Id '$id'." }
    $type = $Setting['Type']
    if ($type -notin $script:SupportedTypes) { throw "${Source}/${id}: unsupported Type '$type'." }
    if (-not $Setting['Description']) { throw "${Source}/${id}: Description is required." }
    if ($Setting.ContainsKey('Editions')) {
        foreach ($e in @($Setting.Editions)) { if ($e -notin $script:Editions) { throw "${Source}/${id}: unknown edition '$e'." } }
    }
    $require = {
        param([string[]]$Fields)
        foreach ($f in $Fields) { if (-not $Setting.ContainsKey($f) -or $null -eq $Setting[$f] -or "$($Setting[$f])" -eq '') { throw "${Source}/${id}: '$f' is required for $type." } }
    }
    switch ($type) {
        'Registry' {
            & $require 'Hive', 'Path', 'Name', 'Kind', 'Value'
            if ($Setting.Hive -notin 'Machine', 'User') { throw "${Source}/${id}: Hive must be Machine or User." }
            if ($Setting.Kind -notin $script:SupportedKinds) { throw "${Source}/${id}: Kind must be one of $($script:SupportedKinds -join ', ')." }
            if ($Setting.Path -match '^(HK|Registry::)|^\\|\.\.') { throw "${Source}/${id}: Path must be relative to the hive (no 'HKLM:\', no '..')." }
            if ($Setting.ContainsKey('ValueByEdition')) {
                foreach ($e in $Setting.ValueByEdition.Keys) { if ($e -notin $script:Editions) { throw "${Source}/${id}: unknown edition '$e' in ValueByEdition." } }
            }
        }
        'AppxPackage' {
            & $require 'Name'
            if ($Setting.Name -notmatch '^[A-Za-z0-9][A-Za-z0-9.\-]+$') { throw "${Source}/${id}: invalid Appx Name." }
            if ($Setting['State'] -and $Setting.State -ne 'Absent') { throw "${Source}/${id}: only State = 'Absent' is supported for Appx." }
        }
        'OptionalFeature' {
            & $require 'FeatureName', 'State'
            if ($Setting.State -notin 'Enabled', 'Disabled') { throw "${Source}/${id}: State must be Enabled or Disabled." }
        }
        'LanguagePack' {
            & $require 'Language'
            if ($Setting.Language -notmatch '^[a-z]{2,3}-[A-Z]{2}$') { throw "${Source}/${id}: Language must look like es-ES." }
        }
        'File' {
            & $require 'Source', 'Destination'
            if ($Setting.Source -match '\.\.' -or [IO.Path]::IsPathRooted($Setting.Source)) { throw "${Source}/${id}: Source must be relative to the provisioning root, without '..'." }
            if ($Setting.Destination -notmatch '^\{GuildaData\}[\\/]') { throw "${Source}/${id}: Destination must be under {GuildaData}." }
        }
        'WinGetPackage' {
            & $require 'PackageId'
            if ($Setting.PackageId -notmatch '^[A-Za-z0-9][A-Za-z0-9.+_-]{1,127}$') { throw "${Source}/${id}: invalid PackageId '$($Setting.PackageId)'." }
            if ($Setting['Source'] -and $Setting.Source -notin 'winget', 'msstore') { throw "${Source}/${id}: Source must be winget or msstore." }
            if ($Setting['Scope'] -and $Setting.Scope -notin 'Machine', 'User', 'Any') { throw "${Source}/${id}: Scope must be Machine, User or Any." }
            if ($Setting['Version'] -and $Setting.Version -notmatch '^[0-9A-Za-z][0-9A-Za-z.+_-]*$') { throw "${Source}/${id}: invalid Version." }
            # Custom installer arguments are passed as one argument to winget (no shell), but keep them boring.
            if ($Setting['Custom'] -and $Setting.Custom -notmatch '^[A-Za-z0-9 =/_.:,-]+$') { throw "${Source}/${id}: Custom contains unsupported characters." }
        }
        'OfficeC2R' {
            & $require 'ProductId', 'Languages'
            if ($Setting.ProductId -notin $script:OfficeProducts) { throw "${Source}/${id}: ProductId must be one of $($script:OfficeProducts -join ', ')." }
            if ($Setting['Channel'] -and $Setting.Channel -notin $script:OfficeChannels) { throw "${Source}/${id}: Channel must be one of $($script:OfficeChannels -join ', ')." }
            foreach ($l in @($Setting.Languages)) { if ($l -cnotmatch '^([a-z]{2,3}-[a-z]{2,4}|MatchOS)$') { throw "${Source}/${id}: invalid Office language '$l' (use lowercase, e.g. es-es)." } }
            foreach ($a in @($Setting['ExcludeApps'] | Where-Object { $_ })) { if ($a -notin $script:OfficeApps) { throw "${Source}/${id}: unknown ExcludeApp '$a'." } }
        }
        'WslDistribution' {
            & $require 'Distribution'
            if ($Setting.Distribution -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{1,63}$') { throw "${Source}/${id}: invalid Distribution name." }
        }
        'PowerShellModule' {
            # Added by Get-GuildaLocalPackage for a local package's module (W9); installed for all users.
            & $require 'Name', 'SourceRoot'
            if ($Setting.Name -cnotmatch '^Guilda\.Local\.[A-Z][A-Za-z0-9]{1,39}$') { throw "${Source}/${id}: only local package modules (Guilda.Local.*) are installed this way." }
        }
    }
    if ($Setting.ContainsKey('Optional') -and $Setting.Optional -isnot [bool]) { throw "${Source}/${id}: Optional must be `$true or `$false." }
}

function Get-GuildaProfile {
    <#
    .SYNOPSIS
        Loads a profile (<ProfilesRoot>/<Name>.psd1), resolves Includes and validates every setting.
    .OUTPUTS
        Hashtable with Name, Description, Version and the flattened, validated Settings list.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidatePattern('^[a-z0-9][a-z0-9-]{0,31}$')][string]$Name,
        [Parameter(Mandatory)][string]$ProfilesRoot,
        [string[]]$Chain = @()
    )
    if ($Name -in $Chain) { throw "Profile include cycle: $(($Chain + $Name) -join ' -> ')" }
    $file = Join-Path $ProfilesRoot "$Name.psd1"
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { throw "Profile '$Name' not found ($file)." }
    $data = Import-PowerShellDataFile -LiteralPath $file

    $settings = [System.Collections.Generic.List[hashtable]]::new()
    $notices = [System.Collections.Generic.List[string]]::new()
    foreach ($inc in @($data['Includes'] | Where-Object { $_ })) {
        $child = Get-GuildaProfile -Name $inc -ProfilesRoot $ProfilesRoot -Chain ($Chain + $Name)
        foreach ($s in $child.Settings) { $settings.Add($s) }
        foreach ($n in $child.LegalNotices) { if ($n -notin $notices) { $notices.Add($n) } }
    }
    # A notice the user must accept before the profile is applied (W8: the pentest profile, spec 7.6).
    if ($data.ContainsKey('LegalNotice')) {
        if ($data.LegalNotice -isnot [string] -or $data.LegalNotice.Trim().Length -lt 20) { throw "Profile '$Name': LegalNotice must be a non-empty text." }
        if ($data.LegalNotice -notin $notices) { $notices.Add($data.LegalNotice) }
    }
    foreach ($s in @($data['Settings'])) {
        Test-GuildaSettingDefinition -Setting $s -Source $Name
        $settings.Add($s)
    }
    $dupes = $settings | Group-Object { $_.Id } | Where-Object Count -GT 1
    if ($dupes) { throw "Duplicate setting Id(s) in profile '$Name': $(($dupes.Name) -join ', ')" }

    @{ Name = $Name; Description = $data['Description']; Version = $data['Version']; Settings = @($settings); LegalNotices = @($notices) }
}

# =================================================================================================
# Engine
# =================================================================================================

function Get-GuildaDesiredRegistryValue {
    param([Parameter(Mandatory)][hashtable]$Setting, [Parameter(Mandatory)][string]$Edition)
    if ($Setting.ContainsKey('ValueByEdition') -and $Setting.ValueByEdition.ContainsKey($Edition)) { return $Setting.ValueByEdition[$Edition] }
    $Setting.Value
}

function Test-GuildaRegistryValueEqual {
    param($Current, [string]$Kind, $Desired)
    if (-not $Current.Exists -or $Current.Kind -ne $Kind) { return $false }
    switch ($Kind) {
        'DWord' { return ([uint32]([int64]$Current.Value -band 0xFFFFFFFF)) -eq ([uint32]([int64]$Desired -band 0xFFFFFFFF)) }
        'QWord' { return [int64]$Current.Value -eq [int64]$Desired }
        default { return [string]::Equals([string]$Current.Value, [string]$Desired, [StringComparison]::Ordinal) }
    }
}

function Get-GuildaSettingTarget {
    <# Expands one setting into concrete targets (a User registry setting has one per user hive). #>
    param([Parameter(Mandatory)][hashtable]$Setting, [string[]]$UserTargets)
    switch ($Setting.Type) {
        'Registry' {
            if ($Setting.Hive -eq 'Machine') { return , @{ Root = 'HKLM'; Label = "HKLM\$($Setting.Path)\$($Setting.Name)" } }
            $targets = @()
            if ('CurrentUser' -in $UserTargets) { $targets += @{ Root = 'HKCU'; Label = "HKCU\$($Setting.Path)\$($Setting.Name)" } }
            if ('DefaultUser' -in $UserTargets) { $targets += @{ Root = 'HKDU'; Label = "DefaultUser\$($Setting.Path)\$($Setting.Name)" } }
            return $targets
        }
        'AppxPackage' { return , @{ Label = "appx:$($Setting.Name)" } }
        'OptionalFeature' { return , @{ Label = "feature:$($Setting.FeatureName)" } }
        'File' { return , @{ Label = "file:$($Setting.Destination)" } }
        'LanguagePack' { return , @{ Label = "language:$($Setting.Language)" } }
        'WinGetPackage' { return , @{ Label = "winget:$($Setting.PackageId)" } }
        'OfficeC2R' { return , @{ Label = "office:$($Setting.ProductId)" } }
        'WslDistribution' { return , @{ Label = "wsl:$($Setting.Distribution)" } }
        'PowerShellModule' { return , @{ Label = "module:$($Setting.Name)" } }
    }
}

function Invoke-GuildaSettingTarget {
    <# Reads, compares and (in Apply mode) changes one target. Returns a result + journal entry. #>
    param(
        [Parameter(Mandatory)][hashtable]$Setting, [Parameter(Mandatory)][hashtable]$Target,
        [Parameter(Mandatory)][string]$Edition, [Parameter(Mandatory)][hashtable]$Tokens,
        [Parameter(Mandatory)][bool]$Apply, [string]$BackupDir, [string]$ProvisioningRoot
    )

    $result = [ordered]@{ Id = $Setting.Id; Type = $Setting.Type; Target = $Target.Label; Action = 'NoChange'; Before = $null; After = $null; Reversible = $true; Message = $null }

    switch ($Setting.Type) {
        'Registry' {
            $path = $Setting.Path
            $desired = Expand-GuildaToken -Value (Get-GuildaDesiredRegistryValue -Setting $Setting -Edition $Edition) -Tokens $Tokens
            $current = Get-GuildaRegistryValue -Root $Target.Root -Path $path -Name $Setting.Name
            $result.Before = @{ Exists = $current.Exists; Kind = $current.Kind; Value = $current.Value }
            $result.After = @{ Exists = $true; Kind = $Setting.Kind; Value = $desired }
            $result.Root = $Target.Root; $result.Path = $path; $result.Name = $Setting.Name
            if (Test-GuildaRegistryValueEqual -Current $current -Kind $Setting.Kind -Desired $desired) { return $result }
            if (-not $Apply) { $result.Action = 'WouldChange'; return $result }
            if ($BackupDir) {
                $file = Join-Path $BackupDir ("{0}-{1}.reg" -f $Target.Root, ($path -replace '[\\/:*?"<>| ]', '_'))
                if (-not (Test-Path -LiteralPath $file)) { $null = Export-GuildaRegistryKey -Root $Target.Root -Path $path -File $file }
            }
            Set-GuildaRegistryValue -Root $Target.Root -Path $path -Name $Setting.Name -Kind $Setting.Kind -Value $desired -Confirm:$false
            $verify = Get-GuildaRegistryValue -Root $Target.Root -Path $path -Name $Setting.Name
            if (-not (Test-GuildaRegistryValueEqual -Current $verify -Kind $Setting.Kind -Desired $desired)) { throw "Verification failed: value did not stick (blocked by policy or permissions?)." }
            $result.Action = 'Changed'
        }
        'AppxPackage' {
            $result.Reversible = $false
            $state = Get-GuildaAppxState -Name $Setting.Name
            $result.Before = @{ Installed = $state.Installed; Provisioned = $state.Provisioned }
            $result.After = @{ Installed = $false; Provisioned = $false }
            $result.Name = $Setting.Name
            if (-not $state.Installed -and -not $state.Provisioned) { return $result }
            if (-not $Apply) { $result.Action = 'WouldChange'; return $result }
            Remove-GuildaAppx -Name $Setting.Name -Confirm:$false
            $result.Action = 'Changed'
            $result.Message = 'Not undoable from the journal: reinstall from the Microsoft Store if needed.'
        }
        'OptionalFeature' {
            $state = Get-GuildaOptionalFeatureState -FeatureName $Setting.FeatureName
            $result.Before = @{ State = $state }; $result.After = @{ State = $Setting.State }; $result.Name = $Setting.FeatureName
            if ($state -eq 'Absent') { $result.Action = 'NotApplicable'; $result.Message = 'Feature not present on this build.'; return $result }
            if ($state -eq $Setting.State) { return $result }
            if (-not $Apply) { $result.Action = 'WouldChange'; return $result }
            Set-GuildaOptionalFeatureState -FeatureName $Setting.FeatureName -State $Setting.State -Confirm:$false
            $result.Action = 'Changed'; $result.Message = 'May require a restart.'
        }
        'LanguagePack' {
            $installed = Test-GuildaLanguageInstalled -Language $Setting.Language
            $result.Before = @{ Installed = $installed }; $result.After = @{ Installed = $true }; $result.Name = $Setting.Language
            if ($installed) { return $result }
            if (-not $Apply) { $result.Action = 'WouldChange'; return $result }
            Set-GuildaLanguagePack -Language $Setting.Language -State Present -Confirm:$false
            $result.Action = 'Changed'; $result.Message = 'Downloaded from Windows Update; change the display language in Settings > Time & language.'
        }
        'File' {
            # Local packages (W9) keep their files next to package.psd1.
            $src = Join-Path ($Setting['SourceRoot'] ?? $ProvisioningRoot) $Setting.Source
            if (-not (Test-Path -LiteralPath $src -PathType Leaf)) { throw "Source file not found: $src" }
            $dst = Expand-GuildaToken -Value $Setting.Destination -Tokens $Tokens
            $srcHash = (Get-FileHash -LiteralPath $src -Algorithm SHA256).Hash
            $exists = Test-Path -LiteralPath $dst -PathType Leaf
            $dstHash = if ($exists) { (Get-FileHash -LiteralPath $dst -Algorithm SHA256).Hash } else { $null }
            $result.Before = @{ Exists = $exists; Sha256 = $dstHash; Backup = $null }
            $result.After = @{ Exists = $true; Sha256 = $srcHash }
            $result.Destination = $dst
            if ($dstHash -eq $srcHash) { return $result }
            if (-not $Apply) { $result.Action = 'WouldChange'; return $result }
            if ($exists -and $BackupDir) {
                $backup = Join-Path $BackupDir ("file-{0}-{1}" -f $Setting.Id, (Split-Path -Leaf $dst))
                Copy-Item -LiteralPath $dst -Destination $backup -Force
                $result.Before.Backup = $backup
            }
            $dir = Split-Path -Parent $dst
            if (-not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Path $dir -Force }
            Copy-Item -LiteralPath $src -Destination $dst -Force
            $result.Action = 'Changed'
        }
        'WinGetPackage' {
            # Present-only: an installed package is left alone (any version); upgrades are winget's job.
            $source = if ($Setting['Source']) { $Setting.Source } else { 'winget' }
            $scope = if ($Setting['Scope']) { $Setting.Scope } else { 'Machine' }
            $state = Get-GuildaWinGetPackageState -PackageId $Setting.PackageId -Source $source
            $result.Before = @{ Installed = $state.Installed; Version = $state.Version }
            $result.After = @{ Installed = $true; Version = $Setting['Version'] }
            $result.Name = $Setting.PackageId; $result.Source = $source
            if ($state.Installed) { return $result }
            if (-not $Apply) { $result.Action = 'WouldChange'; return $result }
            $reboot = Install-GuildaWinGetPackage -PackageId $Setting.PackageId -Source $source -Scope $scope -Version $Setting['Version'] -Custom $Setting['Custom'] -Confirm:$false
            $result.Action = 'Changed'
            if ($reboot) { $result.Message = 'Restart required to finish the installation.' }
        }
        'OfficeC2R' {
            $languages = @($Setting.Languages)
            $state = Get-GuildaOfficeState
            $result.Before = @{ Installed = ($Setting.ProductId -in $state.ProductIds); ProductIds = @($state.ProductIds); Version = $state.Version }
            $result.After = @{ Installed = $true }
            $dir = Join-Path $Tokens.GuildaData 'office'
            $result.Name = $Setting.ProductId; $result.Languages = $languages; $result.Directory = $dir
            if ($Setting.ProductId -in $state.ProductIds) { return $result }
            if (-not $Apply) { $result.Action = 'WouldChange'; return $result }
            if (-not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Path $dir -Force }
            $channel = if ($Setting['Channel']) { $Setting.Channel } else { 'Current' }
            $xml = Get-GuildaOfficeConfigurationXml -ProductId $Setting.ProductId -Languages $languages -Channel $channel -ExcludeApps @($Setting['ExcludeApps'] | Where-Object { $_ })
            $config = Join-Path $dir 'configuration.xml'
            Set-Content -LiteralPath $config -Value $xml -Encoding utf8
            $setup = Get-GuildaOfficeSetup -Directory $dir -Confirm:$false
            Invoke-GuildaOfficeSetup -SetupPath $setup -ConfigurationPath $config -Confirm:$false
            $after = Get-GuildaOfficeState
            if ($Setting.ProductId -notin $after.ProductIds) { throw "Office setup finished but $($Setting.ProductId) is not registered in Click-to-Run." }
            $result.Action = 'Changed'
            $result.Message = 'Open Word and sign in with your Microsoft 365 work or school account to activate it.'
        }
        'WslDistribution' {
            $present = $Setting.Distribution -in @(Get-GuildaWslDistribution)
            $result.Before = @{ Installed = $present }; $result.After = @{ Installed = $true }; $result.Name = $Setting.Distribution
            $result.Reversible = $false
            if ($present) { return $result }
            if (-not $Apply) { $result.Action = 'WouldChange'; return $result }
            Install-GuildaWslDistribution -Distribution $Setting.Distribution -Confirm:$false
            $result.Action = 'Changed'
            $result.Message = "Open '$($Setting.Distribution)' once from Start to create your Linux user. A restart may be needed first if WSL was just installed."
        }
        'PowerShellModule' {
            # Both names are compared, so a manifest removed from the package is removed here too.
            $files = @("$($Setting.Name).psm1", "$($Setting.Name).psd1")
            $dst = Join-Path $Tokens.ModulesRoot $Setting.Name
            $hashOf = { param($dir) ($files | ForEach-Object { $f = Join-Path $dir $_; if (Test-Path -LiteralPath $f) { "$_=" + (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash } else { "$_=-" } }) -join ';' }
            $exists = Test-Path -LiteralPath $dst -PathType Container
            $want = & $hashOf $Setting.SourceRoot
            $have = if ($exists) { & $hashOf $dst } else { $null }
            $result.Before = @{ Exists = $exists; Hash = $have; Backup = $null }
            $result.After = @{ Exists = $true; Hash = $want }
            $result.Destination = $dst
            if ($have -eq $want) { return $result }
            if (-not $Apply) { $result.Action = 'WouldChange'; return $result }
            if ($exists -and $BackupDir) {
                $backup = Join-Path $BackupDir "module-$($Setting.Name)"
                Copy-Item -LiteralPath $dst -Destination $backup -Recurse -Force
                $result.Before.Backup = $backup
            }
            if ($exists) { Remove-Item -LiteralPath $dst -Recurse -Force }
            $null = New-Item -ItemType Directory -Path $dst -Force
            foreach ($f in $files) {
                $from = Join-Path $Setting.SourceRoot $f
                if (Test-Path -LiteralPath $from -PathType Leaf) { Copy-Item -LiteralPath $from -Destination (Join-Path $dst $f) -Force }
            }
            $result.Action = 'Changed'
            $result.Message = "Import-Module $($Setting.Name) in a new PowerShell 7 window."
        }
    }
    $result
}

function Invoke-GuildaProfile {
    <#
    .SYNOPSIS
        Tests or applies a resolved profile and returns one result per target.
    .DESCRIPTION
        Mode Test reports what would change (Action = WouldChange) without touching the system.
        Mode Apply records the previous state of every changed target in <StateRoot>/runs/<RunId>/journal.json,
        exports touched registry keys, changes the system and verifies each registry write.
        A failing target is reported as Failed and the run continues with the rest.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$Definition,
        [ValidateSet('Test', 'Apply')][string]$Mode = 'Test',
        [ValidateSet('CurrentUser', 'DefaultUser')][string[]]$UserTargets = @('CurrentUser', 'DefaultUser'),
        [Parameter(Mandatory)][string]$StateRoot,
        [Parameter(Mandatory)][string]$ProvisioningRoot,
        [Parameter(Mandatory)][string]$GuildaData,
        # Where local package modules are installed for all users (W9).
        [string]$ModulesRoot = (Join-Path ($env:ProgramFiles ?? '/opt') 'PowerShell/Modules'),
        [string]$Edition = (Get-GuildaWindowsEdition),
        # Ids of Optional settings to include; '*' includes all of them.
        [string[]]$IncludeOptional = @(),
        [string]$RunId = ((Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
    )

    $apply = $Mode -eq 'Apply'
    $tokens = @{ GuildaData = $GuildaData; ProvisioningRoot = $ProvisioningRoot; ModulesRoot = $ModulesRoot }
    $runDir = Join-Path $StateRoot "runs/$RunId"
    $backupDir = $null
    if ($apply) {
        $backupDir = Join-Path $runDir 'backup'
        $null = New-Item -ItemType Directory -Path $backupDir -Force
    }

    $needsDefaultHive = ('DefaultUser' -in $UserTargets) -and @($Definition.Settings | Where-Object { $_.Type -eq 'Registry' -and $_.Hive -eq 'User' }).Count -gt 0
    if ($needsDefaultHive) { Mount-GuildaDefaultUserHive }

    $results = [System.Collections.Generic.List[object]]::new()
    try {
        foreach ($setting in $Definition.Settings) {
            if ($setting.ContainsKey('Editions') -and $Edition -notin @($setting.Editions)) {
                $results.Add([pscustomobject]@{ Id = $setting.Id; Type = $setting.Type; Target = '-'; Action = 'Skipped'; Before = $null; After = $null; Reversible = $true; Message = "Not supported on $Edition (only $(@($setting.Editions) -join ', '))." })
                continue
            }
            if ($setting.ContainsKey('Optional') -and $setting.Optional -and '*' -notin $IncludeOptional -and $setting.Id -notin $IncludeOptional) {
                $results.Add([pscustomobject]@{ Id = $setting.Id; Type = $setting.Type; Target = '-'; Action = 'Skipped'; Before = $null; After = $null; Reversible = $true; Message = "Optional: add it with -IncludeOptional $($setting.Id)." })
                continue
            }
            foreach ($target in Get-GuildaSettingTarget -Setting $setting -UserTargets $UserTargets) {
                try {
                    $r = Invoke-GuildaSettingTarget -Setting $setting -Target $target -Edition $Edition -Tokens $tokens -Apply $apply -BackupDir $backupDir -ProvisioningRoot $ProvisioningRoot
                    $results.Add([pscustomobject]$r)
                    if ($r.Action -eq 'Changed') {
                        Write-GuildaLog -NoConsole -Component $script:Component -Message "Changed $($setting.Id) [$($target.Label)]" -Data @{ runId = $RunId; id = $setting.Id; target = $target.Label }
                    }
                } catch {
                    $results.Add([pscustomobject]@{ Id = $setting.Id; Type = $setting.Type; Target = $target.Label; Action = 'Failed'; Before = $null; After = $null; Reversible = $true; Message = $_.Exception.Message })
                    Write-GuildaLog -NoConsole -Level Error -Component $script:Component -Message "Failed $($setting.Id) [$($target.Label)]: $($_.Exception.Message)" -Data @{ runId = $RunId; id = $setting.Id }
                }
            }
        }
    } finally {
        if ($needsDefaultHive) { Dismount-GuildaDefaultUserHive }
        if ($apply) {
            $journal = [ordered]@{
                schemaVersion = 1; runId = $RunId; profile = $Definition.Name; profileVersion = $Definition.Version
                edition = $Edition; startedBy = [Environment]::UserName; computer = [Environment]::MachineName
                finishedUtc = (Get-Date).ToUniversalTime().ToString('o'); undone = $false
                entries = @($results | Where-Object Action -EQ 'Changed')
            }
            $journal | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $runDir 'journal.json') -Encoding utf8
        }
    }
    @($results)
}

function Export-GuildaWinGetConfiguration {
    <#
    .SYNOPSIS
        Renders the WinGetPackage settings of a resolved profile as a WinGet Configuration document
        (DSC v3 layout, Microsoft.WinGet/Package resources).
    .DESCRIPTION
        For interoperability only (ADR-0010): `winget configure` can apply it on a machine without
        GuildaOS, but it has no journal and cannot be undone with -Undo. Optional packages are
        included only when selected, like in Invoke-GuildaProfile.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][hashtable]$Definition, [string[]]$IncludeOptional = @())
    $q = { param($v) "'" + ([string]$v).Replace("'", "''") + "'" }
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add('# yaml-language-server: $schema=https://aka.ms/dsc/schemas/v3/bundled/config/document.vscode.json')
    $lines.Add("# Generated by GuildaOS from profile '$($Definition.Name)' v$($Definition.Version). Do not edit by hand.")
    $lines.Add('$schema: https://aka.ms/dsc/schemas/v3/bundled/config/document.json')
    $lines.Add('metadata:')
    $lines.Add('  winget:')
    $lines.Add('    processor: dscv3')
    $lines.Add('resources:')
    $count = 0
    foreach ($s in $Definition.Settings | Where-Object { $_.Type -eq 'WinGetPackage' }) {
        if ($s.ContainsKey('Optional') -and $s.Optional -and '*' -notin $IncludeOptional -and $s.Id -notin $IncludeOptional) { continue }
        $count++
        $lines.Add("  - name: $(& $q $s.Id)")
        $lines.Add('    type: Microsoft.WinGet/Package')
        $lines.Add('    properties:')
        $lines.Add("      id: $(& $q $s.PackageId)")
        $lines.Add("      source: $(& $q ($(if ($s['Source']) { $s.Source } else { 'winget' })))")
        $lines.Add("      installMode: 'silent'")
        $lines.Add('      acceptAgreements: true')
        if ($s['Version']) { $lines.Add("      version: $(& $q $s.Version)") }
    }
    if ($count -eq 0) { $lines[$lines.Count - 1] = 'resources: []' }
    ($lines -join "`n") + "`n"
}

function Get-GuildaProvisionRun {
    <# Lists recorded runs (newest first) from <StateRoot>/runs. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$StateRoot, [string]$RunId)
    $runs = Join-Path $StateRoot 'runs'
    if (-not (Test-Path -LiteralPath $runs)) { return @() }
    Get-ChildItem -LiteralPath $runs -Directory | Sort-Object Name -Descending |
        Where-Object { -not $RunId -or $_.Name -eq $RunId } |
        ForEach-Object {
            $j = Join-Path $_.FullName 'journal.json'
            if (Test-Path -LiteralPath $j) { Get-Content -LiteralPath $j -Raw | ConvertFrom-Json }
        }
}

function Undo-GuildaProvisionRun {
    <#
    .SYNOPSIS
        Reverts the changes recorded in a run journal, newest change first.
    .DESCRIPTION
        Registry values are restored to their previous value (or deleted if they did not exist),
        optional features to their previous state and files from their backup (or deleted if new).
        Appx removals are reported as Irreversible. The journal is marked as undone.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param([Parameter(Mandatory)][string]$StateRoot, [Parameter(Mandatory)][string]$RunId)

    $journalFile = Join-Path $StateRoot "runs/$RunId/journal.json"
    if (-not (Test-Path -LiteralPath $journalFile)) { throw "Run '$RunId' not found in $StateRoot." }
    $journal = Get-Content -LiteralPath $journalFile -Raw | ConvertFrom-Json
    if ($journal.undone) { throw "Run '$RunId' was already undone." }
    if (-not $PSCmdlet.ShouldProcess("run $RunId ($(@($journal.entries).Count) change(s))", 'Undo')) { return }

    $entries = @($journal.entries)
    [array]::Reverse($entries)
    $needsHive = @($entries | Where-Object { $_.Type -eq 'Registry' -and $_.Root -eq 'HKDU' }).Count -gt 0
    if ($needsHive) { Mount-GuildaDefaultUserHive }
    $results = [System.Collections.Generic.List[object]]::new()
    try {
        foreach ($e in $entries) {
            $r = [ordered]@{ Id = $e.Id; Target = $e.Target; Action = 'Reverted'; Message = $null }
            try {
                switch ($e.Type) {
                    'Registry' {
                        if ($e.Before.Exists) {
                            Set-GuildaRegistryValue -Root $e.Root -Path $e.Path -Name $e.Name -Kind $e.Before.Kind -Value $e.Before.Value -Confirm:$false
                        } else {
                            Remove-GuildaRegistryValue -Root $e.Root -Path $e.Path -Name $e.Name -Confirm:$false
                        }
                    }
                    'OptionalFeature' { Set-GuildaOptionalFeatureState -FeatureName $e.Name -State $e.Before.State -Confirm:$false }
                    'File' {
                        if ($e.Before.Exists -and $e.Before.Backup) { Copy-Item -LiteralPath $e.Before.Backup -Destination $e.Destination -Force }
                        elseif (-not $e.Before.Exists) { Remove-Item -LiteralPath $e.Destination -Force -ErrorAction SilentlyContinue }
                    }
                    'LanguagePack' { if (-not $e.Before.Installed) { Set-GuildaLanguagePack -Language $e.Name -State Absent -Confirm:$false } }
                    'AppxPackage' { $r.Action = 'Irreversible'; $r.Message = "Reinstall '$($e.Name)' from the Microsoft Store if you want it back." }
                    'WinGetPackage' { if (-not $e.Before.Installed) { Uninstall-GuildaWinGetPackage -PackageId $e.Name -Source $e.Source -Confirm:$false } }
                    'OfficeC2R' {
                        if (-not $e.Before.Installed) {
                            $dir = $e.Directory
                            if (-not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Path $dir -Force }
                            $config = Join-Path $dir 'remove.xml'
                            Set-Content -LiteralPath $config -Value (Get-GuildaOfficeConfigurationXml -ProductId $e.Name -Languages @($e.Languages) -Remove) -Encoding utf8
                            $setup = Join-Path $dir 'setup.exe'
                            if (-not (Test-Path -LiteralPath $setup)) { $setup = Get-GuildaOfficeSetup -Directory $dir -Confirm:$false }
                            Invoke-GuildaOfficeSetup -SetupPath $setup -ConfigurationPath $config -Confirm:$false
                        }
                    }
                    'PowerShellModule' {
                        if (Test-Path -LiteralPath $e.Destination) { Remove-Item -LiteralPath $e.Destination -Recurse -Force }
                        if ($e.Before.Exists -and $e.Before.Backup) { Copy-Item -LiteralPath $e.Before.Backup -Destination $e.Destination -Recurse -Force }
                    }
                    'WslDistribution' { $r.Action = 'Irreversible'; $r.Message = "Not removed automatically, it would delete its files. To remove it: wsl --unregister $($e.Name)" }
                }
            } catch { $r.Action = 'Failed'; $r.Message = $_.Exception.Message }
            $results.Add([pscustomobject]$r)
        }
    } finally { if ($needsHive) { Dismount-GuildaDefaultUserHive } }

    $journal.undone = $true
    $journal | Add-Member -NotePropertyName undoneUtc -NotePropertyValue (Get-Date).ToUniversalTime().ToString('o') -Force
    $journal | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $journalFile -Encoding utf8
    Write-GuildaLog -Component $script:Component -Message "Run $RunId undone." -Data @{ runId = $RunId; reverted = @($results | Where-Object Action -EQ 'Reverted').Count }
    @($results)
}

Export-ModuleMember -Function Get-GuildaWindowsEdition, ConvertTo-GuildaEditionFamily, Get-GuildaProfile,
    Test-GuildaSettingDefinition, Invoke-GuildaProfile, Get-GuildaProvisionRun, Undo-GuildaProvisionRun,
    New-GuildaRestorePoint, Update-GuildaDesktopWallpaper, Get-GuildaOfficeConfigurationXml, Export-GuildaWinGetConfiguration
