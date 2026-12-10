# SPDX-License-Identifier: GPL-3.0-or-later
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.6.0' }

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
    Import-Module (Join-Path $RepoRoot 'provisioning/privsvc/Guilda.PrivSvc.psm1') -Force
}

Describe 'GuildaPrivSvc install settings' {
    It 'keeps the privileges the service and installers need' {
        $p = Get-GuildaPrivSvcPrivilege
        $p | Should -Contain 'SeChangeNotifyPrivilege'
        $p | Should -Contain 'SeImpersonatePrivilege'
    }

    It 'never keeps privileges that would make it more than an installer' -ForEach @(
        'SeDebugPrivilege', 'SeTcbPrivilege', 'SeCreateTokenPrivilege', 'SeAssignPrimaryTokenPrivilege',
        'SeLoadDriverPrivilege', 'SeSystemEnvironmentPrivilege', 'SeManageVolumePrivilege', 'SeShutdownPrivilege'
    ) {
        Get-GuildaPrivSvcPrivilege | Should -Not -Contain $_
    }

    It 'passes the privileges to sc privs joined with slashes' {
        $privs = @(Get-GuildaPrivSvcScArgument | Where-Object { $_[0] -eq 'privs' })
        $privs.Count | Should -Be 1
        $privs[0][1] | Should -Be 'GuildaPrivSvc'
        $privs[0][2] -split '/' | Should -Be (Get-GuildaPrivSvcPrivilege)
    }

    It 'sets recovery, a service SID and the service DACL' {
        $verbs = Get-GuildaPrivSvcScArgument | ForEach-Object { $_[0] }
        $verbs | Should -Be @('privs', 'sidtype', 'failure', 'failureflag', 'sdset')
        $failure = @(Get-GuildaPrivSvcScArgument | Where-Object { $_[0] -eq 'failure' })
        $failure[0] | Should -Contain 'reset='
    }

    It 'quotes the image path' {
        $path = Get-GuildaPrivSvcBinaryPath -InstallDirectory 'C:\Program Files\GuildaOS\privsvc'
        $path | Should -Be ('"' + [IO.Path]::Combine('C:\Program Files\GuildaOS\privsvc', 'GuildaPrivSvc.exe') + '"')
        { Get-GuildaPrivSvcBinaryPath -InstallDirectory 'C:\a"b' } | Should -Throw
    }

    It 'lets interactive users only query the service' {
        $sddl = Get-GuildaPrivSvcServiceSddl
        $iu = [regex]::Match($sddl, '\(A;;([A-Z]+);;;IU\)').Groups[1].Value
        $iu | Should -Not -BeNullOrEmpty
        foreach ($right in 'RP', 'WP', 'DT', 'DC', 'SD', 'WD', 'WO', 'CR') {
            for ($i = 0; $i -lt $iu.Length; $i += 2) { $iu.Substring($i, 2) | Should -Not -Be $right }
        }
    }

    It 'gives the data folder to SYSTEM, read-only to administrators and nothing to users' {
        $sddl = Get-GuildaPrivSvcDataSddl
        $sddl | Should -Match '^O:SYG:SYD:PAI'
        $sddl | Should -Match '\(A;OICI;FA;;;SY\)'
        $sddl | Should -Match '\(A;OICI;FRFX;;;BA\)'
        $sddl | Should -Not -Match ';(BU|AU|WD|IU)\)'
        Test-GuildaPrivSvcAclAdminOnlyWrite -Sddl $sddl | Should -BeTrue
    }
}

Describe 'W9 overlay, builds and layer' {
    It 'keeps the overlay to SYSTEM and administrators, with no inherited entries' {
        $sddl = Get-GuildaPrivSvcOverlaySddl
        $sddl | Should -BeLike 'O:SYG:SYD:PAI*'
        $sddl | Should -Not -Match ';;;(BU|AU|WD|IU)\)'
        Test-GuildaPrivSvcAclAdminOnlyWrite -Sddl $sddl | Should -BeTrue
    }
    It 'lets users only read finished ISOs' {
        $sddl = Get-GuildaPrivSvcBuildOutputSddl
        $sddl | Should -Match '\(A;OICI;FRFX;;;BU\)'
        Test-GuildaPrivSvcAclAdminOnlyWrite -Sddl $sddl | Should -BeTrue
    }
    It 'copies the builder, the provisioning engine with the checker, its helpers and the analyzer settings' {
        $items = Get-GuildaPrivSvcLayerItem
        $items | Should -Be @('builder', 'provisioning', 'tools/common', 'PSScriptAnalyzerSettings.psd1')
        $root = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
        foreach ($i in $items) { Join-Path $root $i | Should -Exist }
        Join-Path $root 'provisioning/local/Test-GuildaLocalPackage.ps1' | Should -Exist
        Join-Path $root 'builder/New-GuildaIso.ps1' | Should -Exist
    }
}

Describe 'Test-GuildaPrivSvcAclAdminOnlyWrite' {
    It 'accepts the usual Program Files ACL' {
        $pf = 'O:SYG:SYD:AI(A;ID;FA;;;S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464)(A;OICIIOID;GA;;;S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464)(A;ID;FA;;;SY)(A;ID;FA;;;BA)(A;ID;0x1200a9;;;BU)(A;OICIIOID;GXGR;;;BU)(A;ID;0x1200a9;;;AC)'
        Test-GuildaPrivSvcAclAdminOnlyWrite -Sddl $pf | Should -BeTrue
    }

    It 'refuses write for <_>' -ForEach @(
        'D:(A;OICI;FA;;;BU)', 'D:(A;;FW;;;AU)', 'D:(A;;0x1301bf;;;BU)', 'D:(A;;WDWO;;;WD)', 'D:(A;;GA;;;IU)',
        'D:(A;;0x4;;;S-1-5-11)', 'D:(A;;FRFW;;;S-1-1-0)'
    ) {
        Test-GuildaPrivSvcAclAdminOnlyWrite -Sddl $_ | Should -BeFalse
    }

    It 'checks extra SIDs such as GuildaUsers' {
        Test-GuildaPrivSvcAclAdminOnlyWrite -Sddl 'D:(A;;FA;;;S-1-5-21-1-2-3-1009)' | Should -BeTrue
        Test-GuildaPrivSvcAclAdminOnlyWrite -Sddl 'D:(A;;FA;;;S-1-5-21-1-2-3-1009)' -ExtraSid 'S-1-5-21-1-2-3-1009' | Should -BeFalse
    }

    It 'ignores deny entries and read-only grants' {
        Test-GuildaPrivSvcAclAdminOnlyWrite -Sddl 'D:(D;;FA;;;BU)(A;;FRFX;;;BU)(A;;0x1200a9;;;WD)' | Should -BeTrue
    }
}

Describe 'Test-GuildaPrivSvcTrustedOwner' {
    It 'trusts SYSTEM, Administrators and TrustedInstaller only' {
        Test-GuildaPrivSvcTrustedOwner -OwnerSid 'S-1-5-18' | Should -BeTrue
        Test-GuildaPrivSvcTrustedOwner -OwnerSid 'S-1-5-32-544' | Should -BeTrue
        Test-GuildaPrivSvcTrustedOwner -OwnerSid 'S-1-5-21-1-2-3-1001' | Should -BeFalse
        Test-GuildaPrivSvcTrustedOwner -OwnerSid 'S-1-5-32-545' | Should -BeFalse
    }
}
