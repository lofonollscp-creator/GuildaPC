# SPDX-License-Identifier: GPL-3.0-or-later
# Reproducible Windows 11 test VMs on Hyper-V (ADR-0006).
# Lifecycle: New-GuildaTestVM -> install Windows -> Save-GuildaVMBaseline -> Restore-GuildaVMBaseline
#            -> Remove-GuildaTestVM.

#Requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot '../../common/Guilda.Common.psm1') -Force

# Marker written into the VM's Notes so that the tooling never touches VMs it did not create.
$script:VmMarker = 'GuildaOS test VM (managed by tools/vm/hyperv/GuildaTestVM.psm1)'
$script:Component = 'vm-hyperv'
$script:DefaultManifest = Join-Path $PSScriptRoot '../../../builder/manifests/iso-hashes.json'

function Assert-GuildaHyperVHost {
    [CmdletBinding()]
    param()
    if (-not (Get-Command -Name New-VM -ErrorAction SilentlyContinue)) {
        throw 'The Hyper-V PowerShell module is not available. Enable it with: Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-All (then reboot).'
    }
    if (-not (Test-GuildaIsAdministrator)) {
        throw 'Run this from an elevated PowerShell 7 session (Hyper-V management requires administrator rights).'
    }
}

function Get-GuildaManagedVM {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name)

    $vm = Get-VM -Name $Name -ErrorAction SilentlyContinue
    if (-not $vm) { throw "VM '$Name' does not exist." }
    if ($vm.Notes -notlike "*$script:VmMarker*") {
        throw "VM '$Name' was not created by GuildaOS tooling (marker missing in Notes). Refusing to touch it."
    }
    return $vm
}

function Get-GuildaTestVM {
    <#
    .SYNOPSIS
        Lists the Hyper-V VMs managed by GuildaOS tooling, with their checkpoints.
    #>
    [CmdletBinding()]
    param([string]$Name = '*')

    Assert-GuildaHyperVHost
    Get-VM -Name $Name -ErrorAction SilentlyContinue |
        Where-Object { $_.Notes -like "*$script:VmMarker*" } |
        ForEach-Object {
            [pscustomobject]@{
                Name        = $_.Name
                State       = $_.State
                Checkpoints = @(Get-VMCheckpoint -VMName $_.Name -ErrorAction SilentlyContinue | ForEach-Object Name)
                Path        = $_.Path
            }
        }
}

function New-GuildaTestVM {
    <#
    .SYNOPSIS
        Creates a Windows 11-ready Hyper-V VM (Gen 2, Secure Boot, vTPM) from an official ISO.
    .DESCRIPTION
        Verifies the ISO hash, then creates a Generation 2 VM with Secure Boot (MicrosoftWindows
        template), a vTPM with a local key protector, a dynamic VHDX and the ISO as first boot
        device. Automatic checkpoints are disabled and standard checkpoints are used so that
        the clean baseline is exact. On failure, everything created so far is removed.
        -NestedVirtualization exposes the host's virtualization extensions to the guest, so that Hyper-V
        and WSL2 (the dev and full profiles) work inside the VM. It needs static memory (always used here)
        and an Intel or AMD host that supports nested virtualization.
    .EXAMPLE
        New-GuildaTestVM -Name guilda-w0 -IsoPath D:\iso\Win11_Eval.iso -ExpectedSha256 <sha256>
    .EXAMPLE
        New-GuildaTestVM -Name guilda-final -IsoPath out\GuildaOS-26H2-<id>.iso -ExpectedSha256 <sha256> -DiskSizeGB 160 -MemoryGB 16 -NestedVirtualization
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9][A-Za-z0-9_-]{0,47}$')][string]$Name,
        [Parameter(Mandatory)][string]$IsoPath,
        [string]$ExpectedSha256,
        [string]$ManifestPath = $script:DefaultManifest,
        [switch]$SkipHashCheck,
        [string]$VmRoot = 'C:\GuildaVMs',
        [ValidateRange(64, 2048)][int]$DiskSizeGB = 80,
        [ValidateRange(4, 256)][int]$MemoryGB = 8,
        [ValidateRange(2, 64)][int]$ProcessorCount = 4,
        [string]$SwitchName = 'Default Switch',
        [switch]$NestedVirtualization
    )

    Assert-GuildaHyperVHost

    if (Get-VM -Name $Name -ErrorAction SilentlyContinue) {
        throw "A VM named '$Name' already exists. Choose another name or remove it with Remove-GuildaTestVM."
    }
    if (-not (Get-VMSwitch -Name $SwitchName -ErrorAction SilentlyContinue)) {
        throw "Virtual switch '$SwitchName' not found. List switches with Get-VMSwitch or pass -SwitchName."
    }

    $iso = Assert-GuildaIsoHash -Path $IsoPath -ExpectedSha256 $ExpectedSha256 -ManifestPath $ManifestPath -SkipHashCheck:$SkipHashCheck -Component $script:Component

    $vmPath = Join-Path $VmRoot $Name
    $vhdPath = Join-Path $vmPath "$Name.vhdx"
    if (Test-Path -LiteralPath $vhdPath) { throw "Disk already exists: $vhdPath. Remove it or choose another -Name." }

    if (-not $PSCmdlet.ShouldProcess($Name, "Create Hyper-V Gen2 VM ($ProcessorCount vCPU, $MemoryGB GB RAM, $DiskSizeGB GB disk, Secure Boot + vTPM) from $($iso.Path)")) {
        return
    }

    $created = $false
    try {
        Write-GuildaLog -Component $script:Component -Message "Creating VM '$Name' in $vmPath"
        $vm = New-VM -Name $Name -Generation 2 -Path $VmRoot `
            -MemoryStartupBytes ([int64]$MemoryGB * 1GB) `
            -NewVHDPath $vhdPath -NewVHDSizeBytes ([int64]$DiskSizeGB * 1GB) `
            -SwitchName $SwitchName
        $created = $true

        Set-VM -VM $vm -AutomaticCheckpointsEnabled $false -CheckpointType Standard `
            -AutomaticStopAction ShutDown -Notes "$script:VmMarker`nISO sha256: $($iso.Sha256)`nCreated: $((Get-Date).ToString('o'))"
        Set-VMProcessor -VM $vm -Count $ProcessorCount
        if ($NestedVirtualization) { Set-VMProcessor -VM $vm -ExposeVirtualizationExtensions $true }
        Set-VMMemory -VM $vm -DynamicMemoryEnabled $false

        Set-VMKeyProtector -VM $vm -NewLocalKeyProtector
        Enable-VMTPM -VM $vm

        $dvd = Add-VMDvdDrive -VM $vm -Path $iso.Path -Passthru
        Set-VMFirmware -VM $vm -EnableSecureBoot On -SecureBootTemplate 'MicrosoftWindows' -FirstBootDevice $dvd

        # Allows Copy-VMFile in later milestones (provisioning tests).
        Enable-VMIntegrationService -VM $vm -Name 'Guest Service Interface'

        Write-GuildaLog -Component $script:Component -Message "VM '$Name' created. Start it, install Windows, shut it down, then run Save-GuildaVMBaseline -Name $Name." -Data @{ vm = $Name; vhd = $vhdPath; iso = $iso.Path; sha256 = $iso.Sha256 }
        return (Get-VM -Name $Name)
    } catch {
        Write-GuildaLog -Level Error -Component $script:Component -Message "VM creation failed, rolling back: $($_.Exception.Message)"
        if ($created) {
            Remove-VM -Name $Name -Force -ErrorAction SilentlyContinue
        }
        if (Test-Path -LiteralPath $vhdPath) { Remove-Item -LiteralPath $vhdPath -Force -ErrorAction SilentlyContinue }
        throw
    }
}

function Save-GuildaVMBaseline {
    <#
    .SYNOPSIS
        Takes the clean-baseline checkpoint of a freshly installed test VM.
    .DESCRIPTION
        The VM must be powered off so the checkpoint is consistent. Unless -KeepIso is given, the
        installation ISO is ejected first. With -Force an existing baseline checkpoint is replaced.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9][A-Za-z0-9_-]{0,47}$')][string]$Name,
        [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9 _.-]{0,63}$')][string]$CheckpointName = 'guilda-clean',
        [switch]$KeepIso,
        [switch]$Force
    )

    Assert-GuildaHyperVHost
    $vm = Get-GuildaManagedVM -Name $Name
    if ($vm.State -ne 'Off') {
        throw "VM '$Name' is $($vm.State). Shut Windows down from inside the guest first (Start > Power > Shut down)."
    }

    $existing = Get-VMCheckpoint -VMName $Name -Name $CheckpointName -ErrorAction SilentlyContinue
    if ($existing -and -not $Force) {
        throw "Checkpoint '$CheckpointName' already exists on '$Name'. Use -Force to replace it."
    }

    if (-not $PSCmdlet.ShouldProcess($Name, "Create baseline checkpoint '$CheckpointName'")) { return }

    if (-not $KeepIso) {
        Get-VMDvdDrive -VMName $Name | Where-Object { $_.Path } | ForEach-Object {
            Set-VMDvdDrive -VMName $Name -ControllerNumber $_.ControllerNumber -ControllerLocation $_.ControllerLocation -Path $null
        }
    }
    if ($existing) { Remove-VMCheckpoint -VMName $Name -Name $CheckpointName -Confirm:$false }

    Checkpoint-VM -Name $Name -SnapshotName $CheckpointName
    Write-GuildaLog -Component $script:Component -Message "Baseline checkpoint '$CheckpointName' saved for '$Name'." -Data @{ vm = $Name; checkpoint = $CheckpointName }
}

function Restore-GuildaVMBaseline {
    <#
    .SYNOPSIS
        Reverts a test VM to its clean-baseline checkpoint (turns it off first if running).
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
    param(
        [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9][A-Za-z0-9_-]{0,47}$')][string]$Name,
        [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9 _.-]{0,63}$')][string]$CheckpointName = 'guilda-clean'
    )

    Assert-GuildaHyperVHost
    $vm = Get-GuildaManagedVM -Name $Name
    $checkpoint = Get-VMCheckpoint -VMName $Name -Name $CheckpointName -ErrorAction SilentlyContinue
    if (-not $checkpoint) { throw "Checkpoint '$CheckpointName' not found on '$Name'. Run Save-GuildaVMBaseline first." }

    if (-not $PSCmdlet.ShouldProcess($Name, "Discard current state and restore checkpoint '$CheckpointName'")) { return }

    if ($vm.State -ne 'Off') {
        Write-GuildaLog -Level Warning -Component $script:Component -Message "Turning off '$Name' (state: $($vm.State)) to restore the baseline."
        Stop-VM -Name $Name -TurnOff -Force
    }
    Restore-VMCheckpoint -VMName $Name -Name $CheckpointName -Confirm:$false
    Write-GuildaLog -Component $script:Component -Message "VM '$Name' restored to '$CheckpointName'." -Data @{ vm = $Name; checkpoint = $CheckpointName }
}

function Remove-GuildaTestVM {
    <#
    .SYNOPSIS
        Deletes a GuildaOS test VM, its checkpoints and (unless -KeepDisk) its disks.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param(
        [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9][A-Za-z0-9_-]{0,47}$')][string]$Name,
        [switch]$KeepDisk
    )

    Assert-GuildaHyperVHost
    $vm = Get-GuildaManagedVM -Name $Name
    if (-not $PSCmdlet.ShouldProcess($Name, 'Delete VM, checkpoints' + $(if ($KeepDisk) { '' } else { ' and disks' }))) { return }

    if ($vm.State -ne 'Off') { Stop-VM -Name $Name -TurnOff -Force }
    $disks = @(Get-VMHardDiskDrive -VMName $Name | ForEach-Object Path)
    Remove-VM -Name $Name -Force

    if (-not $KeepDisk) {
        foreach ($disk in $disks) {
            if (-not $disk) { continue }
            # The current disk may be a checkpoint differencing disk (.avhdx): remove the whole chain
            # of this VM's disks, which all start with the VM name in the same folder.
            $dir = Split-Path -Parent $disk
            Get-ChildItem -LiteralPath $dir -File -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -like "$Name*.vhdx" -or $_.Name -like "$Name*.avhdx" } |
                Remove-Item -Force
        }
    }
    Write-GuildaLog -Component $script:Component -Message "VM '$Name' removed." -Data @{ vm = $Name; disksRemoved = (-not $KeepDisk); disks = $disks }
}

Export-ModuleMember -Function Get-GuildaTestVM, New-GuildaTestVM, Save-GuildaVMBaseline,
    Restore-GuildaVMBaseline, Remove-GuildaTestVM
