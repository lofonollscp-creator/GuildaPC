# SPDX-License-Identifier: GPL-3.0-or-later
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.6.0' }

# The read-only hardware check, the profile recommendation and the first sign-in profile menu, with
# inventories of real kinds of PC (no CIM: the inventory is a plain hashtable).

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
    Import-Module (Join-Path $RepoRoot 'provisioning/hardware/Guilda.Hardware.psm1') -Force

    function script:New-Inventory {
        param([hashtable]$Change = @{})
        # The owner's laptop (2026-12-11): Core Ultra 5 125U, 16 GB, NVMe, Windows with VBS on.
        $i = @{
            IsAdmin = $true; Architecture = 'X64'; CpuName = 'Intel(R) Core(TM) Ultra 5 125U'; Cores = 12; LogicalProcessors = 14
            VirtualizationFirmware = $false; HypervisorPresent = $true; MemoryGB = 16
            Disks = @(@{ Name = 'NVMe SSD'; SizeGB = 477; MediaType = 'SSD'; BusType = 'NVMe' }, @{ Name = 'USB stick'; SizeGB = 58; MediaType = 'Unspecified'; BusType = 'USB' })
            FirmwareType = 'UEFI'; SecureBoot = $true; SecureBootCa2023 = $true; TpmPresent = $true; TpmVersion = '2.0'; VbsRunning = $true
            StorageControllers = @('Standard NVM Express Controller'); NetworkAdapters = @(@{ Name = 'Intel(R) Wi-Fi 6E AX211 160MHz'; Wireless = $true })
            Edition = 'Microsoft Windows 11 Pro'; FirmwareKeyEdition = '[4.0] Professional OEM:DM'; BitLockerOn = $true; SystemDrive = 'C:'
        }
        foreach ($k in $Change.Keys) { $i[$k] = $Change[$k] }
        $i
    }
    function script:Get-Status([hashtable]$Inventory, [string]$Id) {
        (Get-GuildaHardwareCheck -Inventory $Inventory -Language en | Where-Object Id -EQ $Id).Status
    }
}

Describe 'Get-GuildaHardwareCheck' {
    It 'the owner''s laptop passes, with notes for VBS, Wi-Fi only and BitLocker' {
        $c = @(Get-GuildaHardwareCheck -Inventory (New-Inventory) -Language en)
        @($c | Where-Object Status -EQ 'Fail') | Should -HaveCount 0
        ($c | Where-Object Id -EQ 'virt').Status | Should -Be 'Ok'
        ($c | Where-Object Id -EQ 'vbs').Detail | Should -BeLike '*nested*'
        ($c | Where-Object Id -EQ 'network').Status | Should -Be 'Info'
        ($c | Where-Object Id -EQ 'bitlocker').Status | Should -Be 'Warn'
        ($c | Where-Object Id -EQ 'disk').Detail | Should -BeLike '*477 GB*'
    }
    It 'fails <case>' -ForEach @(
        @{ case = 'an ARM64 PC'; id = 'arch'; change = @{ Architecture = 'Arm64' } }
        @{ case = 'legacy BIOS'; id = 'firmware'; change = @{ FirmwareType = 'Legacy' } }
        @{ case = 'no TPM'; id = 'tpm'; change = @{ TpmPresent = $false; TpmVersion = $null } }
        @{ case = 'a TPM 1.2'; id = 'tpm'; change = @{ TpmVersion = '1.2' } }
        @{ case = 'under 4 GB'; id = 'memory'; change = @{ MemoryGB = 2 } }
        @{ case = 'a 32 GB disk'; id = 'disk'; change = @{ Disks = @(@{ Name = 'eMMC'; SizeGB = 32; MediaType = 'SSD'; BusType = 'SATA' }) } }
        @{ case = 'one core'; id = 'cpu'; change = @{ Cores = 1; LogicalProcessors = 2 } }
    ) { Get-Status (New-Inventory $change) $id | Should -Be 'Fail' }
    It 'warns about <case>' -ForEach @(
        @{ case = '6 GB'; id = 'memory'; change = @{ MemoryGB = 6 } }
        @{ case = 'two cores'; id = 'cpu'; change = @{ Cores = 2; LogicalProcessors = 4 } }
        @{ case = 'a 120 GB disk'; id = 'disk'; change = @{ Disks = @(@{ Name = 'SSD'; SizeGB = 120; MediaType = 'SSD'; BusType = 'SATA' }) } }
        @{ case = 'a hard disk'; id = 'disk'; change = @{ Disks = @(@{ Name = 'HDD'; SizeGB = 1000; MediaType = 'HDD'; BusType = 'SATA' }) } }
        @{ case = 'Secure Boot off'; id = 'secureboot'; change = @{ SecureBoot = $false } }
        @{ case = 'no 2023 certificate'; id = 'ca2023'; change = @{ SecureBootCa2023 = $false } }
        @{ case = 'virtualization off'; id = 'virt'; change = @{ HypervisorPresent = $false; VirtualizationFirmware = $false } }
        @{ case = 'an Intel VMD controller'; id = 'storage'; change = @{ StorageControllers = @('Intel RST VMD Controller 467F') } }
        @{ case = 'a Home firmware key'; id = 'licence'; change = @{ FirmwareKeyEdition = '[4.0] CoreSingleLanguage OEM:DM' } }
        @{ case = 'no network adapter'; id = 'network'; change = @{ NetworkAdapters = @() } }
    ) { Get-Status (New-Inventory $change) $id | Should -Be 'Warn' }
    It 'ignores USB disks' {
        Get-Status (New-Inventory @{ Disks = @(@{ Name = 'USB'; SizeGB = 1000; MediaType = 'HDD'; BusType = 'USB' }) }) 'disk' | Should -Be 'Info'
    }
    It 'says to elevate when the TPM and Secure Boot could not be read' {
        $c = Get-GuildaHardwareCheck -Inventory (New-Inventory @{ IsAdmin = $false; TpmPresent = $null; SecureBoot = $null; SecureBootCa2023 = $null; BitLockerOn = $null }) -Language en
        foreach ($id in 'tpm', 'secureboot', 'ca2023', 'bitlocker') {
            ($c | Where-Object Id -EQ $id).Status | Should -Be 'Info'
            ($c | Where-Object Id -EQ $id).Detail | Should -BeLike '*elevated*'
        }
    }
    It 'never mentions a product key, only the edition description' {
        $c = Get-GuildaHardwareCheck -Inventory (New-Inventory) -Language es
        ($c | Where-Object Id -EQ 'licence').Detail | Should -BeLike '*Professional OEM:DM*'
        (Get-Content -Raw (Join-Path $RepoRoot 'provisioning/hardware/Guilda.Hardware.psm1')) | Should -Not -Match 'OA3xOriginalProductKey[^D]'
    }
    It 'has the same messages in Spanish and English' {
        $es = Get-GuildaHardwareCheck -Inventory (New-Inventory) -Language es
        $en = Get-GuildaHardwareCheck -Inventory (New-Inventory) -Language en
        $es.Id | Should -Be $en.Id
        ($es | Where-Object Id -EQ 'memory').Title | Should -Be 'Memoria'
    }
    It 'every message exists in both languages' {
        foreach ($k in 'arch', 'unknown', 'vmd', 'licHome', 'recNone') {
            Get-GuildaHardwareText -Language es -Key $k | Should -Not -BeNullOrEmpty
            Get-GuildaHardwareText -Language en -Key $k | Should -Not -BeNullOrEmpty
        }
    }
    It 'picks Spanish for es and ca, English otherwise' {
        Get-GuildaUiLanguage -Culture 'es-ES' | Should -Be 'es'
        Get-GuildaUiLanguage -Culture 'ca-ES' | Should -Be 'es'
        Get-GuildaUiLanguage -Culture 'en-US' | Should -Be 'en'
    }
}

Describe 'Get-GuildaProfileRecommendation' {
    It '<case>: <profile>, VM <vm> GB' -ForEach @(
        @{ case = 'the owner''s 16 GB laptop'; change = @{}; profile = 'full'; vm = 8; below = $false }
        @{ case = '15.3 GB as Windows reports it'; change = @{ MemoryGB = 15.3 }; profile = 'full'; vm = 8; below = $false }
        @{ case = '32 GB'; change = @{ MemoryGB = 32 }; profile = 'full'; vm = 16; below = $false }
        @{ case = '64 GB'; change = @{ MemoryGB = 64 }; profile = 'full'; vm = 16; below = $false }
        @{ case = '8 GB, 4 cores'; change = @{ MemoryGB = 8; Cores = 4 }; profile = 'standard'; vm = 4; below = $false }
        @{ case = '16 GB without virtualization'; change = @{ HypervisorPresent = $false; VirtualizationFirmware = $false }; profile = 'standard'; vm = 8; below = $false }
        @{ case = '8 GB, 2 cores'; change = @{ MemoryGB = 8; Cores = 2 }; profile = 'lite'; vm = 4; below = $true }
        @{ case = '16 GB, 120 GB disk'; change = @{ Disks = @(@{ Name = 'SSD'; SizeGB = 120; MediaType = 'SSD'; BusType = 'SATA' }) }; profile = 'lite'; vm = 8; below = $true }
        @{ case = '4 GB'; change = @{ MemoryGB = 4 }; profile = 'base'; vm = $null; below = $true }
    ) {
        $r = Get-GuildaProfileRecommendation -Inventory (New-Inventory $change)
        $r.Profile | Should -Be $profile
        $r.VmMemoryGB | Should -Be $vm
        $r.BelowFloor | Should -Be $below
    }
}

Describe 'the profile menu' {
    It 'offers base, lite, standard, full, business, gaming and none, each an existing profile' {
        $o = @(Get-GuildaProfileOption -Language es)
        $o.Profile | Should -Be @('base', 'lite', 'standard', 'full', 'business', 'gaming', 'none')
        foreach ($p in $o.Profile | Where-Object { $_ -ne 'none' }) { Test-Path (Join-Path $RepoRoot "provisioning/profiles/$p.psd1") | Should -BeTrue }
        foreach ($x in $o) { $x.Text | Should -Not -BeNullOrEmpty }
    }
    It 'reads "<answer>" as <expected>' -ForEach @(
        @{ answer = ''; expected = 'standard' }
        @{ answer = '  '; expected = 'standard' }
        @{ answer = '4'; expected = 'full' }
        @{ answer = 'Lite'; expected = 'lite' }
        @{ answer = '5'; expected = 'business' }
        @{ answer = 'gaming'; expected = 'gaming' }
        @{ answer = '0'; expected = 'none' }
        @{ answer = '9'; expected = $null }
        @{ answer = 'pentest'; expected = $null }
    ) { Resolve-GuildaProfileChoice -Answer $answer -Option (Get-GuildaProfileOption -Language en) -Default standard | Should -Be $expected }

    It 'Select-GuildaProfile.ps1 applies nothing with -WhatIf, from a saved report' {
        $inv = New-Inventory @{ MemoryGB = 8 }
        $path = Join-Path $TestDrive 'hardware.json'
        @{ inventory = $inv } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $path
        $script = Join-Path $RepoRoot 'provisioning/Select-GuildaProfile.ps1'
        { & $script -ProfileName full -ReportPath $path -Language en -WhatIf 3>$null 6>$null } | Should -Not -Throw
        { & $script -ProfileName pentest -ReportPath $path -WhatIf } | Should -Throw
    }
    It 'Select-GuildaProfile.ps1 offers only the menu''s profiles' {
        $cmd = Get-Command (Join-Path $RepoRoot 'provisioning/Select-GuildaProfile.ps1')
        $set = $cmd.Parameters['ProfileName'].Attributes.Where({ $_ -is [ValidateSet] }).ValidValues
        @($set) | Should -Be @((Get-GuildaProfileOption -Language en).Profile | Where-Object { $_ -ne 'none' })
    }
}
