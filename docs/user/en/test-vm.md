# Windows 11 test VM (W0)

Everything GuildaOS builds is tested in a VM first. This guide creates a **reproducible** VM from the
official ISO and saves a **clean baseline** (`guilda-clean`) that you can return to at any time.

## 1. Download the official ISO and note its hash

| Use | ISO | Where |
|---|---|---|
| VM (recommended) | Windows 11 Enterprise **Evaluation** (90 days) | Microsoft Evaluation Center |
| Physical PC | Windows 11 (multi-edition, includes Pro) | microsoft.com → Download Windows 11 → "Download Windows 11 Disk Image (ISO)" |

Microsoft publishes the **SHA-256** for each language on the download page. Copy it: the tools refuse
an ISO whose hash does not match. Optionally record it in `builder/manifests/iso-hashes.json`.

> Never use "lite" ISOs from the internet or unofficial activation tools. See
> [ADR-0002](../../decisions/0002-windows-edition-and-licensing.md).

## 2a. Hyper-V (Windows 11 Pro)

```powershell
# once, elevated, then reboot
Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-All

# elevated PowerShell 7, from the repository root
Import-Module .\tools\vm\hyperv\GuildaTestVM.psm1
New-GuildaTestVM -Name guilda-w0 -IsoPath D:\iso\Win11_Eval.iso -ExpectedSha256 <sha256> -WhatIf
New-GuildaTestVM -Name guilda-w0 -IsoPath D:\iso\Win11_Eval.iso -ExpectedSha256 <sha256>
# start it, install Windows, shut it down from inside the guest, then:
Save-GuildaVMBaseline -Name guilda-w0
Restore-GuildaVMBaseline -Name guilda-w0     # back to clean, any time
Remove-GuildaTestVM -Name guilda-w0          # asks for confirmation
```

The VM is Generation 2 with Secure Boot (`MicrosoftWindows` template) and a vTPM, with 4 vCPU,
8 GB RAM and an 80 GB disk by default. The tools only act on VMs that carry the GuildaOS marker
in their *Notes* field.

## 2b. QEMU/KVM (Linux)

```bash
# Debian/Ubuntu: sudo apt install qemu-system-x86 qemu-utils swtpm ovmf
# Fedora:        sudo dnf install qemu-kvm qemu-img swtpm edk2-ovmf
tools/vm/qemu/guilda-vm.sh create   --name guilda-w0 --iso ~/iso/Win11_Eval.iso --sha256 <sha256>
tools/vm/qemu/guilda-vm.sh start    --name guilda-w0          # --headless for VNC on 127.0.0.1:5901
tools/vm/qemu/guilda-vm.sh baseline --name guilda-w0          # after shutting Windows down
tools/vm/qemu/guilda-vm.sh restore  --name guilda-w0
tools/vm/qemu/guilda-vm.sh status   --name guilda-w0
tools/vm/qemu/guilda-vm.sh remove   --name guilda-w0 --yes
```

A baseline saves the disk **and** the UEFI variable store **and** the TPM state.

### Secure Boot and the 2023 certificates

Microsoft's 2011 certificates expire in 2026, and new install media boot a boot manager signed by
the **2023 CA**. A *Secure Boot violation* on the QEMU VM means your distribution's OVMF VARS
template lacks the 2023 keys. Update `ovmf` / `edk2-ovmf`, or pass a suitable template with
`--ovmf-vars`. **Do not disable Secure Boot.**

VMware Workstation Pro is not scripted, but there is a manual guide: [Test the ISO in VMware](vmware-vm.md).

## W0 acceptance checklist

- [ ] Secure Boot on (`Confirm-SecureBootUEFI` → `True` in the guest).
- [ ] TPM 2.0 present (`Get-Tpm`).
- [ ] Windows installed and fully updated.
- [ ] `guilda-clean` baseline saved, and restore brings the VM back to it.
- [ ] Baseline metrics captured with `learning/metrics/Get-GuildaSystemMetrics.ps1 -Label w0-clean`.
