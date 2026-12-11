# Testing the GuildaOS ISO in VMware Workstation Pro

GuildaOS's reference VMs are Hyper-V and QEMU/KVM, which have scripts
([test VM](test-vm.md), ADR-0006). This guide is for those who prefer **VMware Workstation Pro**. In
VMware everything is done by hand, from its interface, and the checks are the same.

It works for any ISO from the builder. It is written for the final VM ISO
([Build the final ISO](final-iso.md), `-Target VM`), which **erases disk 0 without asking**. In a VM,
that disk is the virtual disk, never your PC's.

## 0. Before you start

| What | Details |
|---|---|
| **VMware Workstation Pro**, the latest version | Free. Download it from Broadcom's support portal with a free account. *Workstation Player* will not do: it has no virtual TPM. |
| The ISO and its `.sha256` | `out\GuildaOS-26H2-<id>.iso` and `out\GuildaOS-26H2-<id>.iso.sha256` |
| Space | 160 GB for the virtual disk (it grows as it is used) |
| Memory | **half** your PC's memory: 8 GB on a 16 GB PC, 16 GB on a 32 GB one ([compatibility](compatibility.md)) |

Check the ISO before using it:

```powershell
$iso = 'D:\GuildaPC\out\GuildaOS-26H2-final-vm.iso'
(Get-FileHash $iso -Algorithm SHA256).Hash -eq (Get-Content "$iso.sha256").Split(' ')[0].ToUpper()
```

It must print `True`.

### Hyper-V on your PC and nested virtualization

If your PC runs Hyper-V, or *Memory integrity* / *Core isolation* (VBS), VMware runs on top of the
Windows hypervisor. In that mode there is **no nested virtualization**, so neither Hyper-V nor WSL2 (part
of the full profile) will start inside the VM.

- **Do not turn off** Memory integrity, VBS or Hyper-V on your PC for this: they protect your computer.
- Test everything else in VMware. For Hyper-V and WSL2 inside the VM, use the Hyper-V VM with
  `-NestedVirtualization` ([Build the final ISO](final-iso.md#5-vm-iso-and-test)).
- In that case, leave *Virtualize Intel VT-x/EPT or AMD-V/RVI* **unticked** (step 1). Ticked, it gives
  *Virtualized Intel VT-x/EPT is not supported on this platform*.

## 1. Create the VM

In VMware: **File → New Virtual Machine… → Custom (advanced)**.

| Screen | Choose | Why |
|---|---|---|
| Hardware compatibility | the newest in the list | current firmware and TPM |
| Guest Operating System Installation | **I will install the operating system later** | *Easy Install* adds its own answer file, which would clash with the ISO's `autounattend.xml` |
| Guest Operating System | Microsoft Windows → **Windows 11 x64** | turns on UEFI, Secure Boot and the TPM |
| Name / Location | `guilda-final`, on a disk with space | — |
| Encryption | **Only the files needed to support a TPM are encrypted**, and a password | the virtual TPM needs at least its files encrypted; the virtual disk is not encrypted |
| Firmware Type | **UEFI**, with **Secure Boot** ticked | Windows 11 requires both |
| Processors | 1 processor, 4 cores | — |
| Memory | 8192 MB on a 16 GB PC (16384 MB on a 32 GB one) | more leaves the PC short of memory; close applications before starting it |
| Network Type | **NAT** | the full profile needs the internet (winget) |
| I/O Controller / Disk Type | the proposed ones (NVMe for Windows 11) | Windows has drivers for them |
| Disk | **Create a new virtual disk**, **160 GB**, *Store virtual disk as a single file*, without *Allocate all disk space now* | it grows as it is used |

Keep the encryption password in your password manager: **without it the VM cannot be opened**.

Before *Finish*, in **Customize Hardware…**:

- **New CD/DVD** → *Use ISO image file* → your `GuildaOS-26H2-…iso`, with *Connect at power on* ticked.
- Check that **Trusted Platform Module** is listed and that there is only **one** hard disk.
- **Processors**: tick *Virtualize Intel VT-x/EPT or AMD-V/RVI* only if your PC does **not** use
  Hyper-V or VBS (see above).
- You can remove *Sound Card* and *Printer*.

## 2. Check the firmware before starting

In **VM → Settings → Options → Advanced**: *Firmware type* = **UEFI**, and **Enable secure boot**
ticked. Do not turn Secure Boot off to make something work: Windows 11 needs it, and GuildaOS never
touches it.

## 3. Install

Press **Power on this virtual machine**. The VM ISO boots without "Press any key" (`-NoBootPrompt`),
erases the virtual disk and installs itself. The only thing it asks for is the account password: the
one you gave the builder, which you change at the first sign-in. PowerShell 7, Python, GuildaOS and the
profile menu then run in that order. At the desktop, choose a profile in the menu (it suggests one for
the VM's memory) and accept the UAC prompt. The full profile takes a while; keep the VM online.

## 4. Check

Go through the list in [Build the final ISO, "Check"](final-iso.md#5-vm-iso-and-test). Also run this,
in an **elevated** PowerShell inside the VM:

```powershell
Confirm-SecureBootUEFI                     # True
(Get-Tpm).TpmReady                         # True
[System.Text.Encoding]::ASCII.GetString((Get-SecureBootUEFI db).bytes) -match 'Windows UEFI CA 2023'   # True on up-to-date firmware
Get-Content C:\ProgramData\GuildaOS\logs\guildaos-install.log -Tail 5
```

With Hyper-V active on your PC, Hyper-V and WSL2 failing inside the VM is expected (step 0).

## 5. Clean snapshot

When everything is right, **shut Windows down from inside** (do not suspend it). Then use **VM →
Snapshot → Take Snapshot…** with the name `guilda-clean`. To go back to it, use **VM → Snapshot →
Revert to Snapshot**. With the VM off, the snapshot is complete and holds no running memory.

### VMware Tools (optional)

The tests do not need them: Windows already has drivers for the NVMe disk and the network. If you want
a shared clipboard and display resizing, take the snapshot first, then use **VM → Install VMware
Tools…**. It is VMware software, not part of GuildaOS.

## If something fails

| Symptom | What to do |
|---|---|
| **Secure Boot violation**, or the VM does not boot from the ISO | The VM's Secure Boot database lacks the *Windows UEFI CA 2023* certificate that 2026 media use (ADR-0006). Update VMware Workstation to the latest version and **create a new VM**: a new VM has a new NVRAM. If it still fails, test the ISO on Hyper-V. **Do not turn Secure Boot off and do not modify the ISO.** |
| *Virtualized Intel VT-x/EPT is not supported on this platform* | Your PC uses Hyper-V or VBS: untick *Virtualize Intel VT-x/EPT or AMD-V/RVI* (step 1) |
| *This PC can't run Windows 11* | The TPM or Secure Boot is missing: check the encryption (step 1) and the firmware (step 2) |
| Setup asks for things you did not expect | *Easy Install* got in: delete the VM and create it with *I will install the operating system later* |
| No disk to install on | Use NVMe or SATA, not SCSI (SCSI needs VMware's drivers in Windows) |
| GuildaOS or the profile was not installed | as in [Build the final ISO, "If something fails"](final-iso.md#if-something-fails) |
| You lost the encryption password | The VM cannot be opened: delete it and create it again |
