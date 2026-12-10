# SPDX-License-Identifier: GPL-3.0-or-later
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.6.0' }

# The Hyper-V cmdlets only exist on Windows hosts with Hyper-V enabled. These tests define
# global stubs so that the module logic can be exercised anywhere (including Linux CI), and
# then mock them inside the module scope to assert on the calls made.

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
    $env:GUILDA_LOG_DIR = Join-Path ([IO.Path]::GetTempPath()) "guilda-test-logs-$([guid]::NewGuid())"

    # Stub signatures: only the parameters the module uses. [switch] where the real cmdlet has one.
    $script:HyperVStubs = [ordered]@{
        'New-VM'                      = 'Name, Generation, Path, MemoryStartupBytes, NewVHDPath, NewVHDSizeBytes, SwitchName'
        'Get-VM'                      = 'Name'
        'Set-VM'                      = 'VM, AutomaticCheckpointsEnabled, CheckpointType, AutomaticStopAction, Notes'
        'Remove-VM'                   = 'Name, [switch]$Force'
        'Stop-VM'                     = 'Name, [switch]$TurnOff, [switch]$Force'
        'Set-VMProcessor'             = 'VM, Count, ExposeVirtualizationExtensions'
        'Set-VMMemory'                = 'VM, DynamicMemoryEnabled'
        'Set-VMKeyProtector'          = 'VM, [switch]$NewLocalKeyProtector'
        'Enable-VMTPM'                = 'VM'
        'Add-VMDvdDrive'              = 'VM, Path, [switch]$Passthru'
        'Get-VMDvdDrive'              = 'VMName'
        'Set-VMDvdDrive'              = 'VMName, ControllerNumber, ControllerLocation, Path'
        'Set-VMFirmware'              = 'VM, EnableSecureBoot, SecureBootTemplate, FirstBootDevice'
        'Enable-VMIntegrationService' = 'VM, Name'
        'Get-VMSwitch'                = 'Name'
        'Get-VMCheckpoint'            = 'VMName, Name'
        'Checkpoint-VM'               = 'Name, SnapshotName'
        'Restore-VMCheckpoint'        = 'VMName, Name'
        'Remove-VMCheckpoint'         = 'VMName, Name'
        'Get-VMHardDiskDrive'         = 'VMName'
    }
    # Always define them, even where the Hyper-V module exists (e.g. CI runners): functions win
    # over cmdlets in command lookup, so the module calls these untyped stubs, never the real cmdlets.
    foreach ($c in $HyperVStubs.Keys) {
        $params = ($HyperVStubs[$c] -split ',\s*' | ForEach-Object { if ($_ -like '`[*') { $_ } else { "`$$_" } }) -join ', '
        $body = "[CmdletBinding(SupportsShouldProcess)] param($params) "
        Set-Item -Path "function:global:$c" -Value ([scriptblock]::Create($body))
    }

    Import-Module (Join-Path $RepoRoot 'tools/vm/hyperv/GuildaTestVM.psm1') -Force

    $script:Iso = Join-Path $TestDrive 'win11.iso'
    [IO.File]::WriteAllText($Iso, 'fake iso content')
    $script:IsoHash = (Get-FileHash $Iso -Algorithm SHA256).Hash.ToLowerInvariant()
    $script:Marker = 'GuildaOS test VM (managed by tools/vm/hyperv/GuildaTestVM.psm1)'
}

AfterAll {
    # Do not leave the stubs shadowing the real Hyper-V cmdlets in the caller's session.
    foreach ($c in $HyperVStubs.Keys) { Remove-Item -Path "function:global:$c" -ErrorAction SilentlyContinue }
    if (Test-Path $env:GUILDA_LOG_DIR) { Remove-Item $env:GUILDA_LOG_DIR -Recurse -Force }
    Remove-Item Env:GUILDA_LOG_DIR -ErrorAction SilentlyContinue
}

Describe 'New-GuildaTestVM' {
    BeforeEach {
        Mock -ModuleName GuildaTestVM Test-GuildaIsAdministrator { $true }
        Mock -ModuleName GuildaTestVM Get-VMSwitch { [pscustomobject]@{ Name = 'Default Switch' } }
        Mock -ModuleName GuildaTestVM Get-VM { $null }
        Mock -ModuleName GuildaTestVM New-VM { [pscustomobject]@{ Name = $Name } }
        foreach ($c in 'Set-VM', 'Set-VMProcessor', 'Set-VMMemory', 'Set-VMKeyProtector', 'Enable-VMTPM',
            'Set-VMFirmware', 'Enable-VMIntegrationService', 'Remove-VM') {
            Mock -ModuleName GuildaTestVM $c { }
        }
        Mock -ModuleName GuildaTestVM Add-VMDvdDrive { [pscustomobject]@{ Path = 'dvd' } }
        $script:VmRoot = Join-Path $TestDrive "vms-$([guid]::NewGuid())"
    }

    It 'creates a Gen2 VM with Secure Boot, vTPM and the ISO as first boot device' {
        New-GuildaTestVM -Name 'guilda-w0' -IsoPath $Iso -ExpectedSha256 $IsoHash -VmRoot $VmRoot 6>$null

        Should -Invoke -ModuleName GuildaTestVM New-VM -Times 1 -ParameterFilter {
            $Generation -eq 2 -and $Name -eq 'guilda-w0' -and $NewVHDSizeBytes -eq 80GB -and $MemoryStartupBytes -eq 8GB
        }
        Should -Invoke -ModuleName GuildaTestVM Set-VMFirmware -Times 1 -ParameterFilter {
            $EnableSecureBoot -eq 'On' -and $SecureBootTemplate -eq 'MicrosoftWindows' -and $FirstBootDevice
        }
        Should -Invoke -ModuleName GuildaTestVM Set-VMKeyProtector -Times 1 -ParameterFilter { $NewLocalKeyProtector }
        Should -Invoke -ModuleName GuildaTestVM Enable-VMTPM -Times 1
        Should -Invoke -ModuleName GuildaTestVM Set-VM -Times 1 -ParameterFilter {
            $AutomaticCheckpointsEnabled -eq $false -and $CheckpointType -eq 'Standard' -and $Notes -like "*$Marker*"
        }
        Should -Invoke -ModuleName GuildaTestVM Add-VMDvdDrive -Times 1 -ParameterFilter { $Path -eq (Resolve-Path $Iso).ProviderPath }
    }

    It 'exposes virtualization extensions only with -NestedVirtualization' {
        New-GuildaTestVM -Name 'guilda-w0' -IsoPath $Iso -ExpectedSha256 $IsoHash -VmRoot $VmRoot 6>$null
        Should -Invoke -ModuleName GuildaTestVM Set-VMProcessor -Times 0 -ParameterFilter { $ExposeVirtualizationExtensions }
        New-GuildaTestVM -Name 'guilda-full' -IsoPath $Iso -ExpectedSha256 $IsoHash -VmRoot $VmRoot -NestedVirtualization 6>$null
        Should -Invoke -ModuleName GuildaTestVM Set-VMProcessor -Times 1 -ParameterFilter { $ExposeVirtualizationExtensions -eq $true }
    }

    It 'refuses a wrong ISO hash before creating anything' {
        { New-GuildaTestVM -Name 'guilda-w0' -IsoPath $Iso -ExpectedSha256 ('0' * 64) -VmRoot $VmRoot 6>$null } | Should -Throw '*mismatch*'
        Should -Invoke -ModuleName GuildaTestVM New-VM -Times 0
    }

    It 'refuses when a VM with that name exists' {
        Mock -ModuleName GuildaTestVM Get-VM { [pscustomobject]@{ Name = 'guilda-w0' } }
        { New-GuildaTestVM -Name 'guilda-w0' -IsoPath $Iso -ExpectedSha256 $IsoHash -VmRoot $VmRoot } | Should -Throw '*already exists*'
        Should -Invoke -ModuleName GuildaTestVM New-VM -Times 0
    }

    It 'refuses without elevation' {
        Mock -ModuleName GuildaTestVM Test-GuildaIsAdministrator { $false }
        { New-GuildaTestVM -Name 'guilda-w0' -IsoPath $Iso -ExpectedSha256 $IsoHash -VmRoot $VmRoot } | Should -Throw '*elevated*'
    }

    It 'refuses a missing virtual switch' {
        Mock -ModuleName GuildaTestVM Get-VMSwitch { $null }
        { New-GuildaTestVM -Name 'guilda-w0' -IsoPath $Iso -ExpectedSha256 $IsoHash -VmRoot $VmRoot } | Should -Throw '*switch*'
    }

    It 'rejects unsafe VM names' -ForEach @(@{ n = '../x' }, @{ n = 'a b' }, @{ n = '-lead' }) {
        { New-GuildaTestVM -Name $n -IsoPath $Iso -ExpectedSha256 $IsoHash } | Should -Throw
    }

    It 'enforces Windows 11 minimums (4 GB RAM, 64 GB disk, 2 vCPU)' {
        { New-GuildaTestVM -Name 'x' -IsoPath $Iso -ExpectedSha256 $IsoHash -MemoryGB 2 } | Should -Throw
        { New-GuildaTestVM -Name 'x' -IsoPath $Iso -ExpectedSha256 $IsoHash -DiskSizeGB 32 } | Should -Throw
        { New-GuildaTestVM -Name 'x' -IsoPath $Iso -ExpectedSha256 $IsoHash -ProcessorCount 1 } | Should -Throw
    }

    It 'does nothing with -WhatIf' {
        New-GuildaTestVM -Name 'guilda-w0' -IsoPath $Iso -ExpectedSha256 $IsoHash -VmRoot $VmRoot -WhatIf 6>$null
        Should -Invoke -ModuleName GuildaTestVM New-VM -Times 0
    }

    It 'rolls back the VM when a later step fails' {
        Mock -ModuleName GuildaTestVM Enable-VMTPM { throw 'TPM failure' }
        { New-GuildaTestVM -Name 'guilda-w0' -IsoPath $Iso -ExpectedSha256 $IsoHash -VmRoot $VmRoot 6>$null } | Should -Throw '*TPM failure*'
        Should -Invoke -ModuleName GuildaTestVM Remove-VM -Times 1 -ParameterFilter { $Name -eq 'guilda-w0' }
    }
}

Describe 'Save-GuildaVMBaseline' {
    BeforeEach {
        Mock -ModuleName GuildaTestVM Test-GuildaIsAdministrator { $true }
        Mock -ModuleName GuildaTestVM Get-VM { [pscustomobject]@{ Name = 'guilda-w0'; State = 'Off'; Notes = $Marker } }
        Mock -ModuleName GuildaTestVM Get-VMCheckpoint { $null }
        Mock -ModuleName GuildaTestVM Get-VMDvdDrive { [pscustomobject]@{ Path = 'C:\iso\w.iso'; ControllerNumber = 0; ControllerLocation = 1 } }
        Mock -ModuleName GuildaTestVM Set-VMDvdDrive { }
        Mock -ModuleName GuildaTestVM Checkpoint-VM { }
        Mock -ModuleName GuildaTestVM Remove-VMCheckpoint { }
    }

    It 'ejects the ISO and creates the guilda-clean checkpoint' {
        Save-GuildaVMBaseline -Name 'guilda-w0' 6>$null
        Should -Invoke -ModuleName GuildaTestVM Set-VMDvdDrive -Times 1 -ParameterFilter { $null -eq $Path }
        Should -Invoke -ModuleName GuildaTestVM Checkpoint-VM -Times 1 -ParameterFilter { $SnapshotName -eq 'guilda-clean' }
    }

    It 'keeps the ISO with -KeepIso' {
        Save-GuildaVMBaseline -Name 'guilda-w0' -KeepIso 6>$null
        Should -Invoke -ModuleName GuildaTestVM Set-VMDvdDrive -Times 0
    }

    It 'requires the VM to be off' {
        Mock -ModuleName GuildaTestVM Get-VM { [pscustomobject]@{ Name = 'guilda-w0'; State = 'Running'; Notes = $Marker } }
        { Save-GuildaVMBaseline -Name 'guilda-w0' } | Should -Throw '*Shut Windows down*'
    }

    It 'refuses to overwrite an existing baseline without -Force' {
        Mock -ModuleName GuildaTestVM Get-VMCheckpoint { [pscustomobject]@{ Name = 'guilda-clean' } }
        { Save-GuildaVMBaseline -Name 'guilda-w0' } | Should -Throw '*-Force*'
        Save-GuildaVMBaseline -Name 'guilda-w0' -Force 6>$null
        Should -Invoke -ModuleName GuildaTestVM Remove-VMCheckpoint -Times 1
        Should -Invoke -ModuleName GuildaTestVM Checkpoint-VM -Times 1
    }

    It 'never touches VMs it did not create' {
        Mock -ModuleName GuildaTestVM Get-VM { [pscustomobject]@{ Name = 'work-vm'; State = 'Off'; Notes = 'my real VM' } }
        { Save-GuildaVMBaseline -Name 'work-vm' } | Should -Throw '*Refusing*'
        Should -Invoke -ModuleName GuildaTestVM Checkpoint-VM -Times 0
    }
}

Describe 'Restore-GuildaVMBaseline' {
    BeforeEach {
        Mock -ModuleName GuildaTestVM Test-GuildaIsAdministrator { $true }
        Mock -ModuleName GuildaTestVM Get-VMCheckpoint { [pscustomobject]@{ Name = 'guilda-clean' } }
        Mock -ModuleName GuildaTestVM Stop-VM { }
        Mock -ModuleName GuildaTestVM Restore-VMCheckpoint { }
    }

    It 'turns a running VM off and restores the checkpoint' {
        Mock -ModuleName GuildaTestVM Get-VM { [pscustomobject]@{ Name = 'guilda-w0'; State = 'Running'; Notes = $Marker } }
        Restore-GuildaVMBaseline -Name 'guilda-w0' -Confirm:$false 3>$null 6>$null
        Should -Invoke -ModuleName GuildaTestVM Stop-VM -Times 1 -ParameterFilter { $TurnOff }
        Should -Invoke -ModuleName GuildaTestVM Restore-VMCheckpoint -Times 1 -ParameterFilter { $Name -eq 'guilda-clean' }
    }

    It 'fails clearly when there is no baseline' {
        Mock -ModuleName GuildaTestVM Get-VM { [pscustomobject]@{ Name = 'guilda-w0'; State = 'Off'; Notes = $Marker } }
        Mock -ModuleName GuildaTestVM Get-VMCheckpoint { $null }
        { Restore-GuildaVMBaseline -Name 'guilda-w0' -Confirm:$false } | Should -Throw '*Save-GuildaVMBaseline*'
    }
}

Describe 'Remove-GuildaTestVM' {
    BeforeEach {
        Mock -ModuleName GuildaTestVM Test-GuildaIsAdministrator { $true }
        Mock -ModuleName GuildaTestVM Get-VM { [pscustomobject]@{ Name = 'guilda-w0'; State = 'Off'; Notes = $Marker } }
        Mock -ModuleName GuildaTestVM Stop-VM { }
        Mock -ModuleName GuildaTestVM Remove-VM { }
        $script:DiskDir = Join-Path $TestDrive "disks-$([guid]::NewGuid())"
        New-Item -ItemType Directory $DiskDir | Out-Null
        'x' | Set-Content (Join-Path $DiskDir 'guilda-w0.vhdx')
        'x' | Set-Content (Join-Path $DiskDir 'guilda-w0_1234.avhdx')
        'x' | Set-Content (Join-Path $DiskDir 'unrelated.vhdx')
        $avhdx = Join-Path $DiskDir 'guilda-w0_1234.avhdx'
        Mock -ModuleName GuildaTestVM Get-VMHardDiskDrive { [pscustomobject]@{ Path = $avhdx } }.GetNewClosure()
    }

    It 'removes the VM and its whole disk chain, but nothing else' {
        Remove-GuildaTestVM -Name 'guilda-w0' -Confirm:$false 6>$null
        Should -Invoke -ModuleName GuildaTestVM Remove-VM -Times 1
        Join-Path $DiskDir 'guilda-w0.vhdx' | Should -Not -Exist
        Join-Path $DiskDir 'guilda-w0_1234.avhdx' | Should -Not -Exist
        Join-Path $DiskDir 'unrelated.vhdx' | Should -Exist
    }

    It 'keeps disks with -KeepDisk' {
        Remove-GuildaTestVM -Name 'guilda-w0' -KeepDisk -Confirm:$false 6>$null
        Join-Path $DiskDir 'guilda-w0.vhdx' | Should -Exist
    }

    It 'does nothing with -WhatIf' {
        Remove-GuildaTestVM -Name 'guilda-w0' -WhatIf
        Should -Invoke -ModuleName GuildaTestVM Remove-VM -Times 0
        Join-Path $DiskDir 'guilda-w0.vhdx' | Should -Exist
    }
}
