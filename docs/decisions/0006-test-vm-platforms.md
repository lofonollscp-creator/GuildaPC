# ADR-0006: Test VMs on both Hyper-V and QEMU/KVM

- **Status:** accepted (owner choice, 2026-12-10)
- **Date:** 2026-12-10
- **Milestone:** W0

## Context

Every image is validated in a VM before any physical PC (spec §0.9, §16.7). The owner wants both
Hyper-V (on Windows 11 Pro) and QEMU/KVM (on Linux, for example from the Linux edition of GuildaOS).

Windows 11 requires UEFI, Secure Boot and TPM 2.0. **Secure Boot CA transition (verified 2026-12):**
the Microsoft 2011 certificates expire in 2026 (UEFI CA 2011 in June, Windows Production PCA 2011 in
October). New install media boot a **2023-CA-signed boot manager**, which fails with a *Secure Boot
violation* on firmware whose DB lacks the 2023 certificates. Microsoft provides a media-reversion
script for old firmware.

## Decision

Two implementations with the same lifecycle verbs: **create → install → baseline → restore → remove**.

| | Hyper-V (`tools/vm/hyperv/GuildaTestVM.psm1`) | QEMU/KVM (`tools/vm/qemu/guilda-vm.sh`) |
|---|---|---|
| Firmware | Generation 2, Secure Boot template `MicrosoftWindows` | OVMF / edk2 Secure Boot build, with MS keys enrolled in the VARS template |
| TPM | vTPM with local key protector | `swtpm` (TPM 2.0) over a UNIX socket |
| Disk | Dynamic VHDX, 80 GB default | qcow2, 80 GB default, SATA (no extra drivers needed). Virtio optional with the virtio-win ISO |
| Network | `Default Switch` (NAT) | user-mode NAT (`-netdev user`), e1000e |
| Clean baseline | Standard checkpoint `guilda-clean` (automatic checkpoints disabled) | Internal qcow2 snapshot `guilda-clean` **plus** copies of the UEFI VARS file and TPM state (the disk snapshot alone does not capture them) |
| ISO check | SHA-256 against `-ExpectedSha256` or the manifest | same, via `sha256sum` |

Both tools refuse to run when the ISO hash does not match, unless the user passes an explicit
skip switch that logs a warning. Every state-changing action supports `-WhatIf` / `--dry-run`.

On QEMU, the OVMF VARS template **must** contain the Microsoft 2023 KEK/DB entries for media
released after the transition. The script reports which template it uses, and the guide explains
how to check it. On Hyper-V, the `MicrosoftWindows` template is kept up to date by the host's
Windows Update.

## Consequences

- Hyper-V checkpoints include vTPM state, which makes them the more faithful "clean snapshot".
- An Enterprise Evaluation VM expires. Restoring the baseline resets the clock (still within the
  evaluation terms), and a new evaluation ISO resets it fully.
- The tools are host-side only and never touch the guest OS beyond attaching media.

## Alternatives considered

- VirtualBox: weaker TPM and Secure Boot support for Windows 11, so it is not included.

## Amendment (2026-12-10): VMware Workstation Pro, manual only

The owner asked for a VMware guide. VMware Workstation Pro (free since Broadcom's licence change) is
documented as a **manual, guide-only** option ([ES](../user/es/vm-vmware.md), [EN](../user/en/vmware-vm.md)):
no scripts, no tests, and Hyper-V/QEMU remain the reference VMs. Its vTPM needs at least TPM-only
encryption of the VM, and with Hyper-V/VBS on the host it has no nested virtualization, so the full
profile's Hyper-V and WSL2 are tested on the Hyper-V VM. Whether its firmware trusts the 2023 CA is
unverified ([log](../verification/2026-12-vmware.md)); the guide's fallback never disables Secure Boot.
Workstation Player is excluded (no vTPM). VirtualBox stays excluded.
