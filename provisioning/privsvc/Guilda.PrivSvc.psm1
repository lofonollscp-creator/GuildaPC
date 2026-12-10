# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
    Pure helpers for installing GuildaPrivSvc: service settings, privileges and ACLs (spec 8.5, ADR-0013).
.DESCRIPTION
    Nothing here changes the system; Install-GuildaPrivSvc.ps1 applies what these functions return, so the
    security-relevant values are unit-tested on any OS.
#>
#Requires -Version 7.4
Set-StrictMode -Version Latest

$script:ServiceName = 'GuildaPrivSvc'
$script:UsersGroup = 'GuildaUsers'

# LocalSystem keeps only these privileges (sc.exe privs). Child processes (winget and the installers it runs)
# inherit the same reduced set. Left out on purpose: SeDebug, SeTcb, SeCreateToken, SeAssignPrimaryToken,
# SeLoadDriver, SeSystemEnvironment, SeManageVolume, SeShutdown, SeCreatePagefile, SeProfileSingleProcess.
$script:RequiredPrivileges = @(
    'SeChangeNotifyPrivilege'      # traverse folders; every process needs it
    'SeImpersonatePrivilege'       # read the pipe client's token
    'SeCreateGlobalPrivilege'      # global named objects (installers, WMI)
    'SeIncreaseQuotaPrivilege'     # installers that start processes
    'SeBackupPrivilege'            # installers and System Restore read protected files
    'SeRestorePrivilege'           # installers replace protected files
    'SeTakeOwnershipPrivilege'     # installers fixing ownership of their own folders
    'SeSecurityPrivilege'          # installers that set audit ACLs
)

function Get-GuildaPrivSvcName { $script:ServiceName }

function Get-GuildaPrivSvcGroupName { $script:UsersGroup }

function Get-GuildaPrivSvcPrivilege {
    <# .SYNOPSIS The privileges the service keeps. #>
    [OutputType([string[]])]
    param()
    , @($script:RequiredPrivileges)
}

function Get-GuildaPrivSvcBinaryPath {
    <#
    .SYNOPSIS
        The service's image path, always quoted (an unquoted path with spaces could start C:\Program.exe).
    #>
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$InstallDirectory)
    $exe = [IO.Path]::Combine($InstallDirectory, 'GuildaPrivSvc.exe')
    if ($exe.Contains('"')) { throw "Install directory must not contain quotes: $InstallDirectory" }
    '"{0}"' -f $exe
}

function Get-GuildaPrivSvcScArgument {
    <#
    .SYNOPSIS
        sc.exe argument lists applied after the service is created: privileges, service SID, recovery.
    .OUTPUTS
        One string array per sc.exe call.
    #>
    [OutputType([object[]])]
    param()
    $name = $script:ServiceName
    @(
        , @('privs', $name, ($script:RequiredPrivileges -join '/'))
        # A restricted service SID would also block writes to HKLM policies; "unrestricted" only gives the
        # service its own SID (NT SERVICE\GuildaPrivSvc) for the data-folder ACL.
        , @('sidtype', $name, 'unrestricted')
        , @('failure', $name, 'reset=', '86400', 'actions=', 'restart/60000/restart/60000//')
        , @('failureflag', $name, '1')
        # Who may control the service: SYSTEM and administrators fully; interactive users may only query it.
        , @('sdset', $name, (Get-GuildaPrivSvcServiceSddl))
    )
}

function Get-GuildaPrivSvcServiceSddl {
    <# .SYNOPSIS Service object DACL: SYSTEM and Administrators full control, interactive users query only. #>
    [OutputType([string])]
    param()
    'D:(A;;CCLCSWRPWPDTLOCRRC;;;SY)(A;;CCDCLCSWRPWPDTLOCRSDRCWDWO;;;BA)(A;;CCLCSWLORC;;;IU)'
}

function Get-GuildaPrivSvcDataSddl {
    <#
    .SYNOPSIS
        Data folder (journal, audit log, state): owned by SYSTEM, inheritance cut, SYSTEM (the service's
        account) full control, administrators read only (they may audit, not rewrite history). Users get nothing:
        %ProgramData% would otherwise let them create files there.
    #>
    [OutputType([string])]
    param()
    'O:SYG:SYD:PAI(A;OICI;FA;;;SY)(A;OICI;FRFX;;;BA)'
}

function Get-GuildaPrivSvcOverlaySddl {
    <#
    .SYNOPSIS
        W9 overlay (%ProgramData%\GuildaOS\overlay) and build work folders: owned by SYSTEM, inheritance cut,
        SYSTEM and Administrators full control, nobody else. Only the service writes local packages there.
    #>
    [OutputType([string])]
    param()
    'O:SYG:SYD:PAI(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)'
}

function Get-GuildaPrivSvcBuildOutputSddl {
    <# .SYNOPSIS Finished ISOs (%ProgramData%\GuildaOS\builds\out): as the overlay, plus read for Users to copy them. #>
    [OutputType([string])]
    param()
    'O:SYG:SYD:PAI(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;FRFX;;;BU)'
}

function Get-GuildaPrivSvcLayerItem {
    <#
    .SYNOPSIS
        What the service runs for W9, copied from the repository to %ProgramFiles%\GuildaOS (admin-only): the
        ISO builder, the provisioning engine with the package checker, its shared helpers and the analyzer
        settings. Paths are relative to the repository root and to %ProgramFiles%\GuildaOS.
    #>
    [OutputType([string[]])]
    param()
    @('builder', 'provisioning', 'tools/common', 'PSScriptAnalyzerSettings.psd1')
}

function Test-GuildaPrivSvcTrustedOwner {
    <#
    .SYNOPSIS
        True when a folder that already exists is owned by SYSTEM, Administrators or TrustedInstaller, so a
        user cannot have prepared it (with links or files) before the service took it over.
    #>
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$OwnerSid)
    $OwnerSid -in @('S-1-5-18', 'S-1-5-32-544', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')
}

function Test-GuildaPrivSvcAclAdminOnlyWrite {
    <#
    .SYNOPSIS
        Checks an ACL in SDDL form: no allow entry for Everyone, Users, Authenticated Users, Interactive or
        GuildaUsers includes a right that writes, deletes, or changes permissions or ownership.
    .PARAMETER Sddl
        The security descriptor to check.
    .PARAMETER ExtraSid
        Further SIDs that must not be able to write (e.g. the GuildaUsers group).
    #>
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Sddl, [string[]]$ExtraSid = @())
    $untrusted = @('WD', 'BU', 'AU', 'IU', 'S-1-1-0', 'S-1-5-32-545', 'S-1-5-11', 'S-1-5-4') + $ExtraSid
    $writeRights = @('FA', 'FW', 'GA', 'GW', 'WD', 'WO', 'SD', 'DC', 'WP', 'CC', 'DT')
    foreach ($m in [regex]::Matches($Sddl, '\((?<type>[^;]*);(?<flags>[^;]*);(?<rights>[^;]*);[^;]*;[^;]*;(?<sid>[^)]*)\)')) {
        if ($m.Groups['type'].Value -ne 'A' -or $m.Groups['sid'].Value -notin $untrusted) { continue }
        $rights = $m.Groups['rights'].Value
        if ($rights -match '^0x') {
            # Hex masks: FILE_WRITE_DATA|FILE_APPEND_DATA|FILE_WRITE_EA|FILE_DELETE_CHILD|FILE_WRITE_ATTRIBUTES|DELETE|WRITE_DAC|WRITE_OWNER|GENERIC_WRITE|GENERIC_ALL
            if (([Convert]::ToInt64($rights, 16) -band 0x500D0156) -ne 0) { return $false }
            continue
        }
        for ($i = 0; $i + 1 -lt $rights.Length; $i += 2) {
            if ($rights.Substring($i, 2) -in $writeRights) { return $false }
        }
    }
    $true
}

Export-ModuleMember -Function Get-GuildaPrivSvcOverlaySddl, Get-GuildaPrivSvcBuildOutputSddl, Get-GuildaPrivSvcLayerItem,
    Get-GuildaPrivSvcName, Get-GuildaPrivSvcGroupName, Get-GuildaPrivSvcPrivilege,
    Get-GuildaPrivSvcBinaryPath, Get-GuildaPrivSvcScArgument, Get-GuildaPrivSvcServiceSddl, Get-GuildaPrivSvcDataSddl,
    Test-GuildaPrivSvcTrustedOwner, Test-GuildaPrivSvcAclAdminOnlyWrite
