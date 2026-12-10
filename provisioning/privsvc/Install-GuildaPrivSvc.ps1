# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
    Installs, updates or removes GuildaPrivSvc, the GuildaOS privileged service (W5, ADR-0013).
.DESCRIPTION
    Run elevated, in a test VM first. It:
      1. creates the local group GuildaUsers and adds -Member (only members may use the service), and
         installs the Microsoft.WinGet.Client module for all users (winget as SYSTEM needs it);
      2. copies the published service from -SourcePath to %ProgramFiles%\GuildaOS\privsvc (admin-only write);
      3. creates %ProgramData%\GuildaOS\privsvc for the journal and audit log, owned by SYSTEM, without
         inherited permissions (users cannot read or plant files there);
      4. registers the service as LocalSystem with a quoted path, a reduced privilege list (sc privs),
         recovery actions and a service DACL, and starts it.
    W9 (ADR-0018) adds:
      5. copies the ISO builder, the provisioning engine (with the local package checker) and its helpers
         from -LayerSourcePath (this repository by default) to %ProgramFiles%\GuildaOS, admin-only;
      6. creates %ProgramData%\GuildaOS\overlay\packages and %ProgramData%\GuildaOS\builds (SYSTEM and
         Administrators only; Users may read finished ISOs in builds\out).
    -Uninstall stops and deletes the service and the program folder; the journal and audit log stay unless
    -RemoveData is given, and the group stays unless -RemoveGroup is given.
.EXAMPLE
    dotnet publish src/guilda-privsvc/src/Guilda.PrivSvc -c Release -r win-x64 --self-contained false -o out/privsvc
    .\provisioning\privsvc\Install-GuildaPrivSvc.ps1 -SourcePath out\privsvc -Member $env:USERNAME -WhatIf
.EXAMPLE
    .\provisioning\privsvc\Install-GuildaPrivSvc.ps1 -Uninstall
#>
#Requires -Version 7.4
[CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'Install')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Install')][string]$SourcePath,
    [Parameter(ParameterSetName = 'Install')][string[]]$Member = @(),
    [Parameter(ParameterSetName = 'Install')][string]$LayerSourcePath = (Join-Path $PSScriptRoot '../..'),
    [Parameter(Mandatory, ParameterSetName = 'Uninstall')][switch]$Uninstall,
    [Parameter(ParameterSetName = 'Uninstall')][switch]$RemoveData,
    [Parameter(ParameterSetName = 'Uninstall')][switch]$RemoveGroup
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Guilda.PrivSvc.psm1') -Force
Import-Module (Join-Path $PSScriptRoot '../../tools/common/Guilda.Common.psm1') -Force

if (-not $IsWindows) { throw 'GuildaPrivSvc is a Windows service: run this on Windows (in a VM first).' }
$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Run this from an elevated PowerShell.' }

$name = Get-GuildaPrivSvcName
$group = Get-GuildaPrivSvcGroupName
$installDir = Join-Path $env:ProgramFiles 'GuildaOS\privsvc'
$dataDir = Join-Path $env:ProgramData 'GuildaOS\privsvc'
$layerRoot = Join-Path $env:ProgramFiles 'GuildaOS'
$overlayDir = Join-Path $env:ProgramData 'GuildaOS\overlay'
$buildsDir = Join-Path $env:ProgramData 'GuildaOS\builds'
$sc = Join-Path $env:SystemRoot 'System32\sc.exe'

function Invoke-Sc {
    param([string[]]$Arguments)
    $output = & $sc @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) { throw "sc.exe $($Arguments[0]) failed ($LASTEXITCODE): $output" }
}

function Stop-AndRemoveService {
    [CmdletBinding(SupportsShouldProcess)]
    param()
    $svc = Get-Service -Name $name -ErrorAction SilentlyContinue
    if (-not $svc) { return }
    if ($PSCmdlet.ShouldProcess($name, 'Stop and delete the service')) {
        if ($svc.Status -ne 'Stopped') { Stop-Service -Name $name -Force; $svc.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(60)) }
        Invoke-Sc @('delete', $name)
        Write-GuildaLog -Component privsvc -Message "Service $name removed"
    }
}

if ($Uninstall) {
    Stop-AndRemoveService
    if ((Test-Path -LiteralPath $installDir) -and $PSCmdlet.ShouldProcess($installDir, 'Delete the program folder')) {
        Remove-Item -LiteralPath $installDir -Recurse -Force
    }
    foreach ($item in Get-GuildaPrivSvcLayerItem) {
        $path = Join-Path $layerRoot $item
        if ((Test-Path -LiteralPath $path) -and $PSCmdlet.ShouldProcess($path, 'Delete the builder and checker copy')) { Remove-Item -LiteralPath $path -Recurse -Force }
    }
    foreach ($dir in $overlayDir, $buildsDir) {
        if ($RemoveData -and (Test-Path -LiteralPath $dir) -and $PSCmdlet.ShouldProcess($dir, 'Delete the local packages overlay / ISO builds')) {
            Remove-Item -LiteralPath $dir -Recurse -Force
        }
    }
    if ($RemoveData -and (Test-Path -LiteralPath $dataDir) -and $PSCmdlet.ShouldProcess($dataDir, 'Delete the journal and audit log')) {
        Remove-Item -LiteralPath $dataDir -Recurse -Force
    }
    if ($RemoveGroup -and (Get-LocalGroup -Name $group -ErrorAction SilentlyContinue) -and $PSCmdlet.ShouldProcess($group, 'Delete the local group')) {
        Remove-LocalGroup -Name $group
    }
    return
}

$source = (Resolve-Path -LiteralPath $SourcePath).ProviderPath
if (-not (Test-Path -LiteralPath (Join-Path $source 'GuildaPrivSvc.exe'))) { throw "$source does not contain GuildaPrivSvc.exe (dotnet publish output)." }
$signature = Get-AuthenticodeSignature -LiteralPath (Join-Path $source 'GuildaPrivSvc.exe')
if ($signature.Status -ne 'Valid') {
    Write-GuildaLog -Component privsvc -Level Warning -Message "GuildaPrivSvc.exe is not signed ($($signature.Status)); fine for a test VM, not for a release."
}

# 1. Group and members
if (-not (Get-LocalGroup -Name $group -ErrorAction SilentlyContinue) -and $PSCmdlet.ShouldProcess($group, 'Create the local group')) {
    $null = New-LocalGroup -Name $group -Description 'GuildaOS: may ask GuildaPrivSvc for approved system changes'
}
foreach ($m in $Member) {
    $present = @(Get-LocalGroupMember -Group $group -ErrorAction SilentlyContinue | Where-Object { $_.Name -like "*\$m" -or $_.Name -eq $m })
    if (-not $present -and $PSCmdlet.ShouldProcess("$m -> $group", 'Add group member')) { Add-LocalGroupMember -Group $group -Member $m }
}

# winget as SYSTEM goes through the Microsoft.WinGet.Client module, which must be available to all users
$pwsh = Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe'
if (-not (Test-Path -LiteralPath $pwsh)) { throw "PowerShell 7 must be installed for all users ($pwsh); the base profile installs it." }
if (-not (Get-Module -ListAvailable -Name Microsoft.WinGet.Client) -and
    $PSCmdlet.ShouldProcess('Microsoft.WinGet.Client', 'Install the PowerShell module for all users from the PowerShell Gallery')) {
    Install-Module -Name Microsoft.WinGet.Client -Scope AllUsers -Repository PSGallery -Force
}

# 2. Program files (inherit the admin-only ACL of %ProgramFiles%)
Stop-AndRemoveService
if ($PSCmdlet.ShouldProcess($installDir, "Copy the service from $source")) {
    if (Test-Path -LiteralPath $installDir) { Remove-Item -LiteralPath $installDir -Recurse -Force }
    $null = New-Item -ItemType Directory -Path $installDir -Force
    Copy-Item -Path (Join-Path $source '*') -Destination $installDir -Recurse -Force
    $groupSid = (New-Object Security.Principal.NTAccount $group).Translate([Security.Principal.SecurityIdentifier]).Value
    $sddl = (Get-Acl -LiteralPath $installDir).Sddl
    if (-not (Test-GuildaPrivSvcAclAdminOnlyWrite -Sddl $sddl -ExtraSid $groupSid)) { throw "$installDir is writable by non-administrators: $sddl" }
}

# 3. Data folders: the journal, then (W9) the overlay and ISO builds. A folder that already exists must not be a
# link and must belong to SYSTEM, Administrators or TrustedInstaller, so no user can have prepared it.
function Initialize-SystemFolder {
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$Path, [string]$Sddl)
    if (-not $PSCmdlet.ShouldProcess($Path, 'Create the folder owned by SYSTEM')) { return }
    if (Test-Path -LiteralPath $Path) {
        $item = Get-Item -LiteralPath $Path -Force
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "$Path is a link; refusing to use it." }
        $owner = (Get-Acl -LiteralPath $Path).GetOwner([Security.Principal.SecurityIdentifier]).Value
        if (-not (Test-GuildaPrivSvcTrustedOwner -OwnerSid $owner)) { throw "$Path already exists and is owned by $owner; check and remove it by hand." }
    } else {
        $null = New-Item -ItemType Directory -Path $Path -Force
    }
    $acl = Get-Acl -LiteralPath $Path
    $acl.SetSecurityDescriptorSddlForm($Sddl)
    Set-Acl -LiteralPath $Path -AclObject $acl
}
Initialize-SystemFolder -Path $dataDir -Sddl (Get-GuildaPrivSvcDataSddl)
Initialize-SystemFolder -Path $overlayDir -Sddl (Get-GuildaPrivSvcOverlaySddl)
Initialize-SystemFolder -Path (Join-Path $overlayDir 'packages') -Sddl (Get-GuildaPrivSvcOverlaySddl)
Initialize-SystemFolder -Path $buildsDir -Sddl (Get-GuildaPrivSvcOverlaySddl)
Initialize-SystemFolder -Path (Join-Path $buildsDir 'out') -Sddl (Get-GuildaPrivSvcBuildOutputSddl)

# 3b. What the service runs for W9: builder and package checker, admin-only like the service itself.
$layerSource = (Resolve-Path -LiteralPath $LayerSourcePath).ProviderPath
foreach ($item in Get-GuildaPrivSvcLayerItem) {
    $from = Join-Path $layerSource $item
    if (-not (Test-Path -LiteralPath $from)) { throw "$from is missing: give -LayerSourcePath the root of the GuildaOS repository." }
}
if ($PSCmdlet.ShouldProcess($layerRoot, "Copy the builder and the local package checker from $layerSource")) {
    $groupSid = (New-Object Security.Principal.NTAccount $group).Translate([Security.Principal.SecurityIdentifier]).Value
    foreach ($item in Get-GuildaPrivSvcLayerItem) {
        $to = Join-Path $layerRoot $item
        if (Test-Path -LiteralPath $to) { Remove-Item -LiteralPath $to -Recurse -Force }
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $to) -Force
        Copy-Item -LiteralPath (Join-Path $layerSource $item) -Destination $to -Recurse -Force
        $sddl = (Get-Acl -LiteralPath $to).Sddl
        if (-not (Test-GuildaPrivSvcAclAdminOnlyWrite -Sddl $sddl -ExtraSid $groupSid)) { throw "$to is writable by non-administrators: $sddl" }
    }
}

# 4. Service
if ($PSCmdlet.ShouldProcess($name, 'Register and start the service as trimmed LocalSystem')) {
    $null = New-Service -Name $name -BinaryPathName (Get-GuildaPrivSvcBinaryPath -InstallDirectory $installDir) `
        -DisplayName 'GuildaOS privileged service' -StartupType Automatic `
        -Description 'Makes the system changes you approve in the GuildaOS assistant, with a journal and undo.'
    foreach ($arguments in Get-GuildaPrivSvcScArgument) { Invoke-Sc $arguments }
    Start-Service -Name $name
    Write-GuildaLog -Component privsvc -Message "Service $name installed and started" -Data @{ path = $installDir; data = $dataDir }
}
