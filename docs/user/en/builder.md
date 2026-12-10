# Building the GuildaOS ISO (W3 builder)

The builder takes **your official Windows 11 ISO** and checks its hash. It then creates an installation
ISO on your own computer, with:

- the updates already integrated;
- the promotional apps of the `base` profile removed;
- the GuildaOS layer inside.

The ISO is **for you only**. Do not publish or share it (ADR-0002). **Always test it in a VM before any physical PC.**

To put the whole GuildaOS release in the ISO and install it at the first sign-in, follow
[Build the final ISO](final-iso.md) (ADR-0021).

## Requirements

| What | Where | Why |
|---|---|---|
| Windows 11, PowerShell 7 **elevated** | — | DISM needs administrator rights |
| **Windows ADK**, only the *Deployment Tools* feature | [ADK download](https://learn.microsoft.com/windows-hardware/get-started/adk-install) | provides `oscdimg.exe`, which writes the ISO |
| The official Windows 11 ISO and its published SHA-256 | [microsoft.com/software-download/windows11](https://www.microsoft.com/software-download/windows11) | the builder stops unless the hash matches |
| The **PowerShell 7 x64 MSI** | [PowerShell releases](https://github.com/PowerShell/PowerShell/releases) | installed at first sign-in so that the profile can be applied |
| 40 GB free | — | extracted media + mounted image + ISO |

## Steps

1. Optional: fill in `builder/manifests/updates.json` from the [Microsoft Update Catalog](https://www.catalog.update.microsoft.com) (see below). If you leave it empty, Windows Update brings the system up to date after installing.
2. Preview the plan without changing anything:
   ```powershell
   .\builder\New-GuildaIso.ps1 -IsoPath D:\iso\Win11_26H2_English_x64.iso -ExpectedSha256 <sha256> `
       -ImageName 'Windows 11 Pro' -PowerShellMsiPath D:\dl\PowerShell-7.x.y-win-x64.msi -WhatIf
   ```
3. Build an unattended ISO for the **VM**. It asks for the password twice and **erases disk 0**:
   ```powershell
   .\builder\New-GuildaIso.ps1 -IsoPath D:\iso\Win11_26H2_English_x64.iso -ExpectedSha256 <sha256> `
       -ImageName 'Windows 11 Pro' -PowerShellMsiPath D:\dl\PowerShell-7.x.y-win-x64.msi `
       -UnattendUserName guilda -UILanguage en-US -DiskMode WipeDisk0 -ConfirmWipeDisk0 -NoBootPrompt
   ```
   Without `-UnattendUserName` the installation is interactive and Setup asks everything.
4. The result is `out\GuildaOS-26H2-<id>.iso`, next to its `.sha256` file. The per-stage report is `work\<id>\build.json`.

| Stage | What it does |
|---|---|
| 01 verify | Checks administrator rights, free space, `oscdimg`, the ISO hash, the update manifest and the MSI signature. With `-ReleaseBundlePath`, also the release zip (`SHA256SUMS`, every file, signature, version) and the Python installer. |
| 02 extract | Copies the media and picks the edition. An `install.esd` is converted to `install.wim`. |
| 03 mount | Mounts the image. |
| 04 updates | Downloads the updates, checks each SHA-256 and signature, then integrates them. |
| 05 debloat | Removes the `base` profile apps. The Store, winget, Windows Security and WebView2 are never removed. |
| 06 inject | Copies GuildaOS to `C:\ProgramData\GuildaOS`, plus the PowerShell MSI and any drivers, and the release bundle and Python installer if given. |
| 07 unattend | Writes `autounattend.xml` with your local account. At the first sign-in: PowerShell 7, then Python and GuildaOS (with a bundle), then the profile. |
| 08 cleanup | Cleans the component store. `/ResetBase` is not used, so updates can still be uninstalled. |
| 09 export | Saves the image, unmounts it and exports your edition alone. |
| 10 iso | Writes a hybrid BIOS + UEFI ISO with the **original signed** boot files. |

If a stage fails while the image is mounted, the image is unmounted and the changes are discarded.

To run again from one stage, for example after installing the ADK: `.\builder\New-GuildaIso.ps1 -Resume <id> -From 10`. An unattended build cannot resume at stage 7 or earlier, because the password would be needed again.

## Filling in `updates.json`

For each of the month's updates (x64, your Windows version):

1. Look up the KB in the Catalog.
2. Download the `.msu`.
3. Record its SHA-256 with `Get-FileHash file.msu`.

The `kind` field is one of `SSU`, `Checkpoint`, `LCU` or `DotNet`.

If the LCU needs an earlier checkpoint update, add it with a lower `order`. It is stored in the same folder as the LCU, and DISM applies it on its own.

Only HTTPS URLs on Microsoft Update servers are accepted. The entry format is the same as in the Spanish guide.

## Testing in the VM

```powershell
$sha = (Get-Content out\GuildaOS-26H2-<id>.iso.sha256).Split(' ')[0]
New-GuildaTestVM -Name guilda-w3 -IsoPath out\GuildaOS-26H2-<id>.iso -ExpectedSha256 $sha
```

Take a snapshot before each test, then check that:

- the VM boots with Secure Boot on;
- the install runs without questions;
- after you sign in, `C:\ProgramData\GuildaOS\logs\firstlogon.log` shows the profile applied within a few minutes;
- Windows Update works;
- Windows Security is on.

## Before a physical PC (generic checklist, spec 16.7)

- [ ] The same ISO passed the VM test.
- [ ] A full, verified backup exists, and the BitLocker recovery key is stored **off** the PC.
- [ ] Use an **interactive** ISO (no `-DiskMode WipeDisk0`), so you pick the partition yourself.
- [ ] If Setup cannot see the disk, put the vendor's network and storage drivers in `builder\drivers\`.
- [ ] Write the USB with Rufus or Microsoft's tool. On a FAT32 USB an `install.wim` over 4 GB must be split (`Split-WindowsImage`); the alternative is an NTFS USB with UEFI:NTFS. Do not disable Secure Boot.
- [ ] When you are done, delete the unattended ISO: it contains the password, Base64-encoded, not encrypted.
