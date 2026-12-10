# SPDX-License-Identifier: GPL-3.0-or-later
# Isolated pentest lab on Hyper-V (W8, ADR-0017): a Private virtual switch with no host or internet
# access, a Kali attacker VM (the official Hyper-V image, downloaded by the user) and an Ubuntu target VM
# (the official cloud image, hash-checked) that runs DVWA and OWASP Juice Shop in containers.
#
# Lifecycle:
#   New-GuildaLab       creates the switch and both VMs. The target boots once on the 'Default Switch' to
#                       install Docker and pull the images, then powers itself off.
#   Complete-GuildaLab  moves the target to the Private switch, detaches and deletes its setup seed and takes
#                       the 'clean' checkpoint of both VMs. From here on the lab never touches the internet.
#   Restore-GuildaLab   goes back to 'clean' after an exercise.
#   Remove-GuildaLab    deletes the VMs, their disks and the switch.
#
# The vulnerable apps only start when the target has no default route (see guilda-lab-start below), so they
# are never reachable from the Default Switch network, even during setup.

#Requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot '../common/Guilda.Common.psm1') -Force

$script:Component = 'lab'
$script:VmMarker = 'GuildaOS lab VM (managed by tools/lab/GuildaLab.psm1)'
$script:SwitchMarker = 'GuildaOS lab switch (managed by tools/lab/GuildaLab.psm1)'
$script:Checkpoint = 'clean'

function Get-GuildaLabSetting {
    <#
    .SYNOPSIS
        The lab's fixed names and addresses. The 10.66.66.0/24 network only exists on the Private switch.
    #>
    [OutputType([pscustomobject])]
    param()
    [pscustomobject]@{
        SwitchName   = 'GuildaLab'
        AttackerName = 'guilda-lab-kali'
        TargetName   = 'guilda-lab-target'
        Network      = '10.66.66.0/24'
        AttackerIp   = '10.66.66.10'
        TargetIp     = '10.66.66.20'
        PrefixLength = 24
        TargetUser   = 'lab'
        Checkpoint   = $script:Checkpoint
    }
}

function Get-GuildaSha256FromSumFile {
    <#
    .SYNOPSIS
        Returns the SHA-256 for one file name from a SHA256SUMS file ("<hash> *<name>" or "<hash>  <name>").
    #>
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Text, [Parameter(Mandatory)][string]$FileName)
    foreach ($line in $Text -split "`r?`n") {
        if ($line -match '^([0-9a-fA-F]{64}) [ *](.+)$' -and $Matches[2] -eq $FileName) { return $Matches[1].ToUpperInvariant() }
    }
    throw "$FileName is not listed in the SHA256SUMS file."
}

function New-GuildaLabSecret {
    # Random console password for the target's 'lab' user: shown once, never stored by GuildaOS.
    [OutputType([string])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Returns a string, changes nothing.')]
    param([ValidateRange(12, 64)][int]$Length = 20)
    $alphabet = 'abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789'
    -join (1..$Length | ForEach-Object { $alphabet[[Security.Cryptography.RandomNumberGenerator]::GetInt32($alphabet.Length)] })
}

function Get-GuildaLabComposeFile {
    <# .SYNOPSIS The compose file for DVWA (with its database) and Juice Shop, published on the lab address only. #>
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$TargetIp)
    @"
# GuildaOS lab target. Deliberately vulnerable apps: only ever run on the isolated GuildaLab switch.
name: guilda-lab
services:
  dvwa:
    image: ghcr.io/digininja/dvwa:latest
    environment:
      DB_SERVER: db
      DB_PASSWORD: `${DVWA_DB_PASSWORD}
    depends_on: [db]
    ports: ["${TargetIp}:80:80"]
    restart: "no"
  db:
    image: docker.io/library/mariadb:10
    environment:
      MYSQL_RANDOM_ROOT_PASSWORD: "1"
      MYSQL_DATABASE: dvwa
      MYSQL_USER: dvwa
      MYSQL_PASSWORD: `${DVWA_DB_PASSWORD}
    volumes: [dvwa-db:/var/lib/mysql]
    restart: "no"
  juice-shop:
    image: docker.io/bkimminich/juice-shop:latest
    ports: ["${TargetIp}:3000:3000"]
    restart: "no"
volumes:
  dvwa-db: {}
"@
}

function Get-GuildaLabStartScript {
    <# .SYNOPSIS The boot-time gate: start the apps only when the VM has no route to the internet. #>
    [OutputType([string])]
    param()
    @'
#!/bin/sh
# GuildaOS lab: start the vulnerable apps only on the isolated network.
set -eu
if [ -n "$(ip route show default)" ]; then
    echo "guilda-lab: this VM has a default route (internet access); not starting the vulnerable apps." >&2
    exit 1
fi
exec docker compose --project-directory /opt/guilda-lab up -d
'@
}

function Get-GuildaLabSeed {
    <#
    .SYNOPSIS
        The cloud-init NoCloud seed for the target: user-data, meta-data and network-config, by file name.
    .DESCRIPTION
        First boot (on the Default Switch, by DHCP): install Docker from Ubuntu's archive, pull and create the
        containers, enable the guilda-lab service, power off. The static lab address is configured from the
        start; once on the Private switch there is no DHCP and no default route, so the gate lets the apps run.
    #>
    [OutputType([Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory)][string]$LoginSecret,
        [Parameter(Mandatory)][string]$DatabaseSecret,
        [string]$SshPublicKey = '',
        [string]$InstanceId = "guilda-lab-target-$([guid]::NewGuid().ToString('n'))"
    )
    if ($LoginSecret -notmatch '^[A-Za-z0-9]{12,64}$' -or $DatabaseSecret -notmatch '^[A-Za-z0-9]{12,64}$') { throw 'Passwords must be 12-64 letters and digits.' }
    if ($SshPublicKey -and $SshPublicKey -notmatch '^(ssh-ed25519|ecdsa-sha2-nistp(256|384|521)|ssh-rsa) [A-Za-z0-9+/]+={0,3}( [A-Za-z0-9@._-]{1,100})?$') {
        throw 'SshPublicKey must be one OpenSSH public key line (ssh-ed25519, ecdsa or ssh-rsa).'
    }
    if ($InstanceId -notmatch '^[A-Za-z0-9-]{1,80}$') { throw 'InstanceId must be letters, digits and dashes.' }
    $s = Get-GuildaLabSetting
    $indent = { param([string]$Text) (($Text.TrimEnd() -split "`r?`n") | ForEach-Object { if ($_) { "      $_" } else { '' } }) -join "`n" }
    $keys = if ($SshPublicKey) { "`n    ssh_authorized_keys:`n      - $SshPublicKey" } else { '' }
    $service = @"
[Unit]
Description=GuildaOS lab: vulnerable web apps (isolated network only)
Requires=docker.service
After=docker.service network-online.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/guilda-lab-start
ExecStop=/usr/bin/docker compose --project-directory /opt/guilda-lab stop

[Install]
WantedBy=multi-user.target
"@
    $userData = @"
#cloud-config
hostname: $($s.TargetName)
users:
  - name: $($s.TargetUser)
    shell: /bin/bash
    groups: [sudo]
    lock_passwd: false
    plain_text_passwd: $LoginSecret$keys
ssh_pwauth: false
package_update: true
packages: [docker.io, docker-compose-v2]
write_files:
  - path: /opt/guilda-lab/compose.yaml
    permissions: '0644'
    content: |
$(& $indent (Get-GuildaLabComposeFile -TargetIp $s.TargetIp))
  - path: /opt/guilda-lab/.env
    permissions: '0600'
    content: |
      DVWA_DB_PASSWORD=$DatabaseSecret
  - path: /usr/local/sbin/guilda-lab-start
    permissions: '0755'
    content: |
$(& $indent (Get-GuildaLabStartScript))
  - path: /etc/systemd/system/guilda-lab.service
    permissions: '0644'
    content: |
$(& $indent $service)
runcmd:
  - [usermod, -aG, docker, $($s.TargetUser)]
  - [docker, compose, --project-directory, /opt/guilda-lab, pull]
  - [docker, compose, --project-directory, /opt/guilda-lab, create]
  - [systemctl, daemon-reload]
  - [systemctl, enable, guilda-lab.service]
power_state:
  mode: poweroff
  message: GuildaOS lab target is ready; run Complete-GuildaLab.
  timeout: 60
  condition: true
"@
    $network = @"
version: 2
ethernets:
  lab0:
    match:
      name: "e*"
    dhcp4: true
    addresses: [$($s.TargetIp)/$($s.PrefixLength)]
"@
    $meta = "instance-id: $InstanceId`nlocal-hostname: $($s.TargetName)`n"
    [ordered]@{ 'user-data' = $userData + "`n"; 'meta-data' = $meta; 'network-config' = $network + "`n" }
}

# --- Hyper-V side (Windows only) -------------------------------------------------------------------------

function Assert-GuildaLabHost {
    if (-not (Get-Command -Name New-VM -ErrorAction SilentlyContinue)) {
        throw 'The Hyper-V PowerShell module is not available. Enable Hyper-V first (Windows Pro, Enterprise or Education).'
    }
    if (-not (Test-GuildaIsAdministrator)) { throw 'Run this from an elevated PowerShell 7 session (Hyper-V needs administrator rights).' }
}

function Get-GuildaLabVM {
    # A lab VM by name, only if GuildaOS created it (marker in Notes); $null when it does not exist.
    param([Parameter(Mandatory)][string]$Name)
    $vm = Get-VM -Name $Name -ErrorAction SilentlyContinue
    if (-not $vm) { return $null }
    if ($vm.Notes -notlike "*$script:VmMarker*") { throw "VM '$Name' was not created by the GuildaOS lab tooling. Refusing to touch it." }
    $vm
}

function Resolve-GuildaQemuImg {
    param([string]$Path)
    if ($Path) { if (Test-Path -LiteralPath $Path -PathType Leaf) { return $Path } throw "qemu-img not found at $Path." }
    $cmd = Get-Command qemu-img -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    $default = Join-Path $env:ProgramFiles 'qemu\qemu-img.exe'
    if (Test-Path -LiteralPath $default -PathType Leaf) { return $default }
    throw 'qemu-img is needed to convert the Ubuntu cloud image to VHDX: winget install SoftwareFreedomConservancy.QEMU'
}

function Write-GuildaSeedIso {
    # Builds an ISO labelled CIDATA from a folder with Windows' own IMAPI2 (no extra tools).
    param([Parameter(Mandatory)][string]$SourceDir, [Parameter(Mandatory)][string]$Path)
    if (-not ('GuildaIsoWriter' -as [type])) {
        Add-Type -TypeDefinition @'
using System; using System.IO; using System.Runtime.InteropServices; using System.Runtime.InteropServices.ComTypes;
public static class GuildaIsoWriter {
    public static void Save(object stream, string path) {
        var source = (IStream)stream;
        var buffer = new byte[65536];
        IntPtr read = Marshal.AllocHGlobal(sizeof(int));
        try {
            using (var file = File.Create(path)) {
                while (true) {
                    source.Read(buffer, buffer.Length, read);
                    int n = Marshal.ReadInt32(read);
                    if (n <= 0) break;
                    file.Write(buffer, 0, n);
                }
            }
        } finally { Marshal.FreeHGlobal(read); }
    }
}
'@
    }
    $image = New-Object -ComObject IMAPI2FS.MsftFileSystemImage
    $image.FileSystemsToCreate = 3   # ISO 9660 + Joliet, so the file names keep their dashes.
    $image.VolumeName = 'CIDATA'
    $image.Root.AddTree($SourceDir, $false)
    [GuildaIsoWriter]::Save($image.CreateResultImage().ImageStream, $Path)
}

function New-GuildaLab {
    <#
    .SYNOPSIS
        Creates the isolated lab: the Private switch, the Kali attacker VM and the Ubuntu target VM.
    .DESCRIPTION
        -UbuntuImage: noble-server-cloudimg-amd64.img from https://cloud-images.ubuntu.com/noble/current/,
        checked against -UbuntuSha256Sums (the SHA256SUMS file from the same folder) or -UbuntuSha256.
        -KaliVhdx: the .vhdx inside Kali's official Hyper-V image (kali.org/get-kali, "Virtual Machines").
        It is copied, so the download stays untouched.
        The target then boots once on the Default Switch to install Docker and pull the images, and powers
        itself off; run Complete-GuildaLab after that. The 'lab' user's console password is printed once.
    .EXAMPLE
        New-GuildaLab -UbuntuImage D:\lab\noble-server-cloudimg-amd64.img -UbuntuSha256Sums D:\lab\SHA256SUMS -KaliVhdx D:\lab\kali\kali.vhdx
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$UbuntuImage,
        [string]$UbuntuSha256Sums,
        [string]$UbuntuSha256,
        [Parameter(Mandatory)][string]$KaliVhdx,
        [string]$SshPublicKey = '',
        [string]$VmRoot = 'C:\GuildaLab\vms',
        [string]$QemuImg = '',
        [string]$SetupSwitch = 'Default Switch',
        [ValidateRange(10, 200)][int]$TargetDiskGB = 20
    )
    Assert-GuildaLabHost
    $s = Get-GuildaLabSetting
    foreach ($name in $s.AttackerName, $s.TargetName) { if (Get-VM -Name $name -ErrorAction SilentlyContinue) { throw "VM '$name' already exists: use Remove-GuildaLab first." } }
    if (-not (Test-Path -LiteralPath $KaliVhdx -PathType Leaf) -or $KaliVhdx -notmatch '\.vhdx$') { throw "KaliVhdx must be the .vhdx from Kali's Hyper-V image: $KaliVhdx" }
    if (-not (Get-VMSwitch -Name $SetupSwitch -ErrorAction SilentlyContinue)) { throw "Setup switch '$SetupSwitch' not found (it gives the target internet access for its one-time setup)." }

    $expected = if ($UbuntuSha256) { $UbuntuSha256 } elseif ($UbuntuSha256Sums) {
        Get-GuildaSha256FromSumFile -Text (Get-Content -Raw -LiteralPath $UbuntuSha256Sums) -FileName (Split-Path -Leaf $UbuntuImage)
    } else { throw 'Give -UbuntuSha256Sums (the SHA256SUMS file next to the image) or -UbuntuSha256.' }
    if (-not (Test-GuildaSha256Format -Value $expected)) { throw 'The expected Ubuntu SHA-256 is not 64 hex digits.' }
    $actual = (Get-FileHash -LiteralPath $UbuntuImage -Algorithm SHA256).Hash
    if ($actual -ne $expected.ToUpperInvariant()) { throw "Ubuntu image hash mismatch: expected $expected, got $actual. Download it again." }
    $qemu = Resolve-GuildaQemuImg -Path $QemuImg

    if (-not $PSCmdlet.ShouldProcess("$($s.SwitchName), $($s.AttackerName), $($s.TargetName)", 'Create the isolated pentest lab (Private switch and two VMs)')) { return }

    $switch = Get-VMSwitch -Name $s.SwitchName -ErrorAction SilentlyContinue
    if ($switch -and $switch.SwitchType -ne 'Private') { throw "A switch named '$($s.SwitchName)' exists and is $($switch.SwitchType), not Private. Rename or remove it." }
    if (-not $switch) { $null = New-VMSwitch -Name $s.SwitchName -SwitchType Private -Notes $script:SwitchMarker }

    $loginSecret = New-GuildaLabSecret
    $seedDir = Join-Path $VmRoot "$($s.TargetName)-seed"
    $seedIso = Join-Path $VmRoot "$($s.TargetName)-seed.iso"
    $targetDisk = Join-Path $VmRoot "$($s.TargetName)\$($s.TargetName).vhdx"
    $kaliDisk = Join-Path $VmRoot "$($s.AttackerName)\$($s.AttackerName).vhdx"
    $created = @()
    try {
        $null = New-Item -ItemType Directory -Force -Path $seedDir, (Split-Path $targetDisk), (Split-Path $kaliDisk)
        $seed = Get-GuildaLabSeed -LoginSecret $loginSecret -DatabaseSecret (New-GuildaLabSecret) -SshPublicKey $SshPublicKey
        foreach ($file in $seed.Keys) { [IO.File]::WriteAllText((Join-Path $seedDir $file), $seed[$file].Replace("`r`n", "`n"), [Text.UTF8Encoding]::new($false)) }
        Write-GuildaSeedIso -SourceDir $seedDir -Path $seedIso
        Remove-Item -LiteralPath $seedDir -Recurse -Force

        Write-GuildaLog -Component $script:Component -Message "Converting the Ubuntu cloud image to $targetDisk"
        & $qemu convert -f qcow2 -O vhdx -o subformat=dynamic $UbuntuImage $targetDisk
        if ($LASTEXITCODE -ne 0) { throw "qemu-img convert failed (exit $LASTEXITCODE)." }
        Resize-VHD -Path $targetDisk -SizeBytes ([int64]$TargetDiskGB * 1GB)
        Copy-Item -LiteralPath $KaliVhdx -Destination $kaliDisk

        $notes = "$script:VmMarker`nCreated: $((Get-Date).ToString('o'))"
        $target = New-VM -Name $s.TargetName -Generation 2 -Path $VmRoot -MemoryStartupBytes 2GB -VHDPath $targetDisk -SwitchName $SetupSwitch
        $created += $s.TargetName
        Set-VM -VM $target -AutomaticCheckpointsEnabled $false -CheckpointType Standard -AutomaticStopAction ShutDown -Notes "$notes`nUbuntu image sha256: $actual"
        Set-VMProcessor -VM $target -Count 2
        Set-VMFirmware -VM $target -EnableSecureBoot On -SecureBootTemplate 'MicrosoftUEFICertificateAuthority'
        $null = Add-VMDvdDrive -VM $target -Path $seedIso

        $kali = New-VM -Name $s.AttackerName -Generation 2 -Path $VmRoot -MemoryStartupBytes 4GB -VHDPath $kaliDisk -SwitchName $s.SwitchName
        $created += $s.AttackerName
        Set-VM -VM $kali -AutomaticCheckpointsEnabled $false -CheckpointType Standard -AutomaticStopAction ShutDown -Notes $notes
        Set-VMProcessor -VM $kali -Count 2
        Set-VMFirmware -VM $kali -EnableSecureBoot On -SecureBootTemplate 'MicrosoftUEFICertificateAuthority'

        Start-VM -VM $target
    } catch {
        Write-GuildaLog -Level Error -Component $script:Component -Message "Lab creation failed, rolling back: $($_.Exception.Message)"
        foreach ($name in $created) { Remove-VM -Name $name -Force -ErrorAction SilentlyContinue }
        foreach ($path in $targetDisk, $kaliDisk, $seedIso, $seedDir) { if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue } }
        throw
    }
    Write-GuildaLog -Component $script:Component -Message "Lab created. The target is installing Docker and the apps, then powers off by itself; then run Complete-GuildaLab." -Data @{ ubuntuSha256 = $actual; kali = $KaliVhdx }
    Write-Host "Target console login: $($s.TargetUser) / $loginSecret  (shown once; GuildaOS does not keep it)" -ForegroundColor Yellow
}

function Complete-GuildaLab {
    <#
    .SYNOPSIS
        Isolates the target once its setup has finished and takes the 'clean' checkpoint of both VMs.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([ValidateRange(1, 240)][int]$TimeoutMinutes = 30)
    Assert-GuildaLabHost
    $s = Get-GuildaLabSetting
    $target = Get-GuildaLabVM -Name $s.TargetName
    $kali = Get-GuildaLabVM -Name $s.AttackerName
    if (-not $target -or -not $kali) { throw 'The lab does not exist: run New-GuildaLab first.' }
    $deadline = (Get-Date).AddMinutes($TimeoutMinutes)
    while ((Get-VM -Name $s.TargetName).State -ne 'Off') {
        if ((Get-Date) -gt $deadline) { throw "The target is still running after $TimeoutMinutes minutes: open its console to see what cloud-init is doing." }
        Write-GuildaLog -Component $script:Component -Message 'Waiting for the target to finish its setup and power off...'
        Start-Sleep -Seconds 30
    }
    if ((Get-VM -Name $s.AttackerName).State -ne 'Off') { throw "Shut down $($s.AttackerName) first, so its checkpoint is consistent." }
    if (-not $PSCmdlet.ShouldProcess($s.TargetName, "Move to the Private switch '$($s.SwitchName)', remove the setup seed and checkpoint '$($s.Checkpoint)'")) { return }

    Connect-VMNetworkAdapter -VMName $s.TargetName -SwitchName $s.SwitchName
    foreach ($dvd in @(Get-VMDvdDrive -VMName $s.TargetName)) {
        if ($dvd.Path -and $dvd.Path -like '*-seed.iso') { $seedPath = $dvd.Path; Remove-VMDvdDrive -VMName $s.TargetName -ControllerNumber $dvd.ControllerNumber -ControllerLocation $dvd.ControllerLocation; Remove-Item -LiteralPath $seedPath -Force -ErrorAction SilentlyContinue }
    }
    foreach ($name in $s.TargetName, $s.AttackerName) {
        if (Get-VMCheckpoint -VMName $name -Name $s.Checkpoint -ErrorAction SilentlyContinue) { Remove-VMCheckpoint -VMName $name -Name $s.Checkpoint }
        Checkpoint-VM -Name $name -SnapshotName $s.Checkpoint
    }
    Write-GuildaLog -Component $script:Component -Message "Lab isolated on '$($s.SwitchName)' and checkpointed as '$($s.Checkpoint)'." -Data @{ target = $s.TargetIp; attacker = $s.AttackerIp }
}

function Restore-GuildaLab {
    <# .SYNOPSIS Turns both lab VMs off and restores their 'clean' checkpoint. #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
    param()
    Assert-GuildaLabHost
    $s = Get-GuildaLabSetting
    foreach ($name in $s.TargetName, $s.AttackerName) {
        $vm = Get-GuildaLabVM -Name $name
        if (-not $vm) { throw "VM '$name' does not exist." }
        if (-not (Get-VMCheckpoint -VMName $name -Name $s.Checkpoint -ErrorAction SilentlyContinue)) { throw "'$name' has no '$($s.Checkpoint)' checkpoint: run Complete-GuildaLab first." }
        if (-not $PSCmdlet.ShouldProcess($name, "Discard the current state and restore '$($s.Checkpoint)'")) { continue }
        if ($vm.State -ne 'Off') { Stop-VM -Name $name -TurnOff -Force }
        Restore-VMCheckpoint -VMName $name -Name $s.Checkpoint
    }
    Write-GuildaLog -Component $script:Component -Message "Lab restored to '$($s.Checkpoint)'."
}

function Remove-GuildaLab {
    <# .SYNOPSIS Deletes the lab VMs, their disks and checkpoints, and the switch if nothing else uses it. #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param([string]$VmRoot = 'C:\GuildaLab\vms')
    Assert-GuildaLabHost
    $s = Get-GuildaLabSetting
    foreach ($name in $s.TargetName, $s.AttackerName) {
        $vm = Get-GuildaLabVM -Name $name
        if (-not $vm -or -not $PSCmdlet.ShouldProcess($name, 'Delete the VM, its checkpoints and disks')) { continue }
        if ($vm.State -ne 'Off') { Stop-VM -Name $name -TurnOff -Force }
        Remove-VM -Name $name -Force
        $dir = Join-Path $VmRoot $name
        if (Test-Path -LiteralPath $dir) { Remove-Item -LiteralPath $dir -Recurse -Force }
    }
    $seedIso = Join-Path $VmRoot "$($s.TargetName)-seed.iso"
    if ((Test-Path -LiteralPath $seedIso) -and $PSCmdlet.ShouldProcess($seedIso, 'Delete the setup seed')) { Remove-Item -LiteralPath $seedIso -Force }
    $switch = Get-VMSwitch -Name $s.SwitchName -ErrorAction SilentlyContinue
    if ($switch -and $switch.Notes -like "*$script:SwitchMarker*") {
        $inUse = @(Get-VMNetworkAdapter -All | Where-Object SwitchName -EQ $s.SwitchName)
        if ($inUse) { Write-GuildaLog -Level Warning -Component $script:Component -Message "Keeping switch '$($s.SwitchName)': other VMs still use it." }
        elseif ($PSCmdlet.ShouldProcess($s.SwitchName, 'Delete the Private switch')) { Remove-VMSwitch -Name $s.SwitchName -Force }
    }
    Write-GuildaLog -Component $script:Component -Message 'Lab removed.'
}

function Get-GuildaLab {
    <# .SYNOPSIS Shows the lab VMs, their state, network and checkpoints. #>
    [CmdletBinding()]
    param()
    Assert-GuildaLabHost
    $s = Get-GuildaLabSetting
    foreach ($name in $s.AttackerName, $s.TargetName) {
        $vm = Get-GuildaLabVM -Name $name
        if (-not $vm) { [pscustomobject]@{ Name = $name; State = 'Missing'; Switch = $null; Address = $null; Checkpoints = @() }; continue }
        [pscustomobject]@{
            Name        = $name
            State       = $vm.State
            Switch      = @(Get-VMNetworkAdapter -VMName $name | ForEach-Object SwitchName) -join ', '
            Address     = if ($name -eq $s.TargetName) { $s.TargetIp } else { $s.AttackerIp }
            Checkpoints = @(Get-VMCheckpoint -VMName $name -ErrorAction SilentlyContinue | ForEach-Object Name)
        }
    }
}

Export-ModuleMember -Function Get-GuildaLabSetting, Get-GuildaSha256FromSumFile, Get-GuildaLabComposeFile, Get-GuildaLabStartScript,
    Get-GuildaLabSeed, New-GuildaLab, Complete-GuildaLab, Restore-GuildaLab, Remove-GuildaLab, Get-GuildaLab
