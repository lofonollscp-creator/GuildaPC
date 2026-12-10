# SPDX-License-Identifier: GPL-3.0-or-later
# GuildaOS provisioning engine (milestone W1, ADR-0009).
#
# A profile is a list of declarative settings. For each one the engine reads the current state,
# compares it with the desired state and, in Apply mode, records the previous state in a run
# journal before changing anything. Every run can be undone from its journal (except settings
# that are irreversible by nature, e.g. removing an Appx package, which are reported as such).
#
# Setting types: Registry, AppxPackage, OptionalFeature, File, LanguagePack.
# Registry settings with Hive = 'User' are applied to the current user and to the Default user
# profile hive (C:\Users\Default\NTUSER.DAT), so that new accounts inherit them.

#Requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot '../../../tools/common/Guilda.Common.psm1') -Force

$script:Component = 'provision'
$script:DefaultHiveMount = 'GuildaDefaultUser'
$script:IdPattern = '^[a-z0-9][a-z0-9.-]{1,79}$'
$script:SupportedTypes = 'Registry', 'AppxPackage', 'OptionalFeature', 'File', 'LanguagePack'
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
    }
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
    foreach ($inc in @($data['Includes'] | Where-Object { $_ })) {
        $child = Get-GuildaProfile -Name $inc -ProfilesRoot $ProfilesRoot -Chain ($Chain + $Name)
        foreach ($s in $child.Settings) { $settings.Add($s) }
    }
    foreach ($s in @($data['Settings'])) {
        Test-GuildaSettingDefinition -Setting $s -Source $Name
        $settings.Add($s)
    }
    $dupes = $settings | Group-Object { $_.Id } | Where-Object Count -GT 1
    if ($dupes) { throw "Duplicate setting Id(s) in profile '$Name': $(($dupes.Name) -join ', ')" }

    @{ Name = $Name; Description = $data['Description']; Version = $data['Version']; Settings = @($settings) }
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
            $src = Join-Path $ProvisioningRoot $Setting.Source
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
        [string]$Edition = (Get-GuildaWindowsEdition),
        [string]$RunId = ((Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
    )

    $apply = $Mode -eq 'Apply'
    $tokens = @{ GuildaData = $GuildaData; ProvisioningRoot = $ProvisioningRoot }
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
    New-GuildaRestorePoint, Update-GuildaDesktopWallpaper
