# Build the final GuildaOS ISO

This guide makes **one ISO** that installs your official Windows 11 with the month's updates, all of
GuildaOS (the assistant, GuildaPrivSvc, the tray with Ctrl+Alt+Space, the PowerShell module, the chat
window and the Claude Code integration) and, at the first sign-in, the profile you choose from a menu that
suggests one for the PC. The only things you type are your account password and that number. The decisions are in [ADR-0021](../../decisions/0021-release-in-iso.md).

> The ISO is **for you only**: do not publish or share it (ADR-0002). It holds your password in Base64,
> not encrypted. **Test it in a VM first**, and only then on a physical PC.

## 0. What the build machine needs

| What | Where |
|---|---|
| Windows 11 with **PowerShell 7.4+**, run **as administrator** | — |
| `git` and the [GitHub CLI](https://cli.github.com) (`gh`), signed in | `winget install Git.Git GitHub.cli` |
| **Windows ADK**, only the *Deployment Tools* feature | [ADK download](https://learn.microsoft.com/windows-hardware/get-started/adk-install) |
| **Hyper-V** turned on, for the test VM | Windows features |
| **60 GB free** (the builder requires 40; the rest is for the bundle, the update cache and the ISO) | — |

## 1. Publish the release and download it

The ISO carries **the same bytes as the release**, not a local build.

1. Tag the head of the branch (it must include ADR-0021) and push the tag:
   ```powershell
   git fetch origin claude/optimistic-maxwell-529zsg
   git tag -a v1.0.0-rc.4 FETCH_HEAD -m 'GuildaOS 1.0.0-rc.4'
   git push origin v1.0.0-rc.4
   ```
   `v1.0.0-rc.1` produced no release (the WinUI shell did not publish); rc.2 fixes it. Never move a tag
   you have pushed: for another attempt, bump the version (`Set-GuildaVersion`, see [release](release.md))
   and tag that.
2. Wait for the **release** workflow (Actions tab). It leaves a **draft** release with
   `GuildaOS-1.0.0-rc.4-win-x64.zip`, `SHA256SUMS` and the SBOM.
3. Download the zip and `SHA256SUMS` **into the same folder**, and check the build attestation:
   ```powershell
   gh release download v1.0.0-rc.4 --repo <owner>/<repo> --pattern 'GuildaOS-*-win-x64.zip' --pattern SHA256SUMS --dir D:\dl
   gh attestation verify D:\dl\GuildaOS-1.0.0-rc.4-win-x64.zip --repo <owner>/<repo>
   ```
   rc.4 is not code-signed, so the attestation is what proves the zip came from your workflow.

## 2. Check out the tag

The builder requires the bundle's version to be the repository's:

```powershell
git clone https://github.com/<owner>/<repo> D:\GuildaPC
cd D:\GuildaPC
git checkout v1.0.0-rc.4
```

## Shortcut: everything in one command

With the repository on the tag (step 2) and your Windows ISO downloaded, `New-GuildaFinalIso.ps1` does
the rest of this guide:

- it downloads the release zip and `SHA256SUMS`, and checks the attestation;
- it downloads the PowerShell 7.6.11 MSI and Python 3.14.11 (stage 01 checks their signatures);
- it runs the builder with every component. At the first sign-in a menu asks for the profile;
  `-Profile standard` (or `base`, `lite`, `full`, `business`, `gaming`) fixes it, with no menu.

```powershell
# First without building anything (it downloads and checks everything):
.\builder\New-GuildaFinalIso.ps1 -IsoPath D:\iso\Win11_26H2_English_x64.iso -ExpectedSha256 <sha256> -UnattendUserName guilda -Target VM -WhatIf
# The VM ISO:
.\builder\New-GuildaFinalIso.ps1 -IsoPath D:\iso\Win11_26H2_English_x64.iso -ExpectedSha256 <sha256> -UnattendUserName guilda -Target VM
```

`-Target PC` builds the physical PC version (Setup asks for the disk). `-RunId <id>` takes the bundle
from a workflow run's artifact instead of the release. A run started by hand (Actions → *release* →
*Run workflow*) builds and attests without creating a release. GitHub offers it only when `release.yml`
is on the repository's default branch. Then continue at step 5 ("Check").

## 3. Download the rest (all official)

| File | Where | Which |
|---|---|---|
| Windows 11 **26H2 x64** ISO in your language | [microsoft.com/software-download/windows11](https://www.microsoft.com/software-download/windows11) | note the **SHA-256** the download page gives |
| **PowerShell 7** x64 MSI | [PowerShell releases](https://github.com/PowerShell/PowerShell/releases) | `PowerShell-7.x.y-win-x64.msi` |
| **Python 3.14** 64-bit installer | [python.org/downloads/windows](https://www.python.org/downloads/windows/) | the *Windows installer (64-bit)*, `python-3.14.z-amd64.exe` (not a pre-release, not the install manager) |

The builder checks the ISO's hash, that the MSI is signed by Microsoft, and that the Python installer is
signed by the *Python Software Foundation* and is 3.14, the wheelhouse's version.
`builder/manifests/updates.json` already lists the December 2026 updates for 26H2.

## 4. Review the plan (nothing changes)

```powershell
$common = @{
    IsoPath             = 'D:\iso\Win11_26H2_English_x64.iso'
    ExpectedSha256      = '<sha256 from Microsoft''s page>'
    ImageName           = 'Windows 11 Pro'
    PowerShellMsiPath   = 'D:\dl\PowerShell-7.x.y-win-x64.msi'
    ReleaseBundlePath   = 'D:\dl\GuildaOS-1.0.0-rc.4-win-x64.zip'
    PythonInstallerPath = 'D:\dl\python-3.14.z-amd64.exe'
    FirstLogonProfile   = 'ask'    # the menu; or base, lite, standard, full, business, gaming
}
.\builder\New-GuildaIso.ps1 @common -WhatIf
```

It runs all of stage 01 and lists the plan. Stage 01 checks the ISO, the zip and its `SHA256SUMS`,
every file of the bundle, the version, Python and the MSI. If something does not match, the message
says what to do.

## 5. VM ISO and test

The VM version **erases disk 0 without asking** and boots without "press any key":

```powershell
.\builder\New-GuildaIso.ps1 @common -UnattendUserName guilda -DiskMode WipeDisk0 -ConfirmWipeDisk0 -NoBootPrompt -BuildId final-vm
```

It asks for the password twice. Then:

```powershell
Import-Module .\tools\vm\hyperv\GuildaTestVM.psm1
$sha = (Get-Content out\GuildaOS-26H2-final-vm.iso.sha256).Split(' ')[0]
New-GuildaTestVM -Name guilda-final -IsoPath out\GuildaOS-26H2-final-vm.iso -ExpectedSha256 $sha `
    -DiskSizeGB 160 -MemoryGB 8 -NestedVirtualization
Start-VM guilda-final
```

`-MemoryGB`: half your PC's memory (8 on a 16 GB PC, 16 on a 32 GB one); `Test-GuildaHardware.ps1` tells
you ([compatibility](compatibility.md)). The full profile's Hyper-V and WSL2 need `-NestedVirtualization`
to work inside the VM. The VM needs the network, because the profile installs software with winget.

**Check** (in the VM, after the first sign-in; the full profile takes a while):

- [ ] At the desktop the profile menu opens, with one marked as suggested; choose one (to test everything,
      `4`, `full`) and accept the UAC prompt.

- [ ] It boots with Secure Boot and installs without questions.
- [ ] `C:\ProgramData\GuildaOS\logs\python-install.log` ends without an error, and `py -3.14 --version` answers.
- [ ] `C:\ProgramData\GuildaOS\logs\guildaos-install.log` ends with *GuildaOS 1.0.0-rc.4 is installed*.
- [ ] `C:\ProgramData\GuildaOS\logs\firstlogon-steps.log` shows the steps in order, and `hardware.json` the
      hardware check. The profile window ends without errors.
- [ ] Restart (Hyper-V and WSL ask for it). After the restart, check that:
  - the Guilda icon is in the tray, and Ctrl+Alt+Space opens the chat;
  - `guilda providers` answers in a new terminal;
  - `Get-Service GuildaPrivSvc` is *Running*;
  - *Guilda chat (Tauri)* is in Start.
- [ ] Windows Security is on and Windows Update works. BitLocker and Secure Boot are untouched.
- [ ] Set up a provider for the assistant ([assistant](assistant.md)). The ISO has no keys.

Take a checkpoint before each test (`Save-GuildaVMBaseline`).

Prefer VMware Workstation Pro? Follow [Test the ISO in VMware](vmware-vm.md) instead of the Hyper-V commands.

## 6. ISO for the physical PC

Build it only when the VM passed everything, and after checking that PC with
`.\provisioning\hardware\Test-GuildaHardware.ps1` ([compatibility](compatibility.md)): if it warns about Intel
VMD/RST or Wi-Fi, add their drivers with `-DriverPath`; if the licence is Home, use `-ImageName 'Windows 11 Home'`. For a PC, do **not** use `WipeDisk0`: with `Interactive`,
Setup lets you choose the disk. Leave out `-NoBootPrompt` too, so the PC does not boot from the USB by
mistake.

```powershell
.\builder\New-GuildaIso.ps1 @common -UnattendUserName <your-user> -BuildId final-pc
```

Write `out\GuildaOS-26H2-final-pc.iso` to a USB drive with a tool that does not change the boot files
(Rufus in DD mode, for example). When you are done, delete the ISO and the `work\final-pc` folder: they
hold your password in Base64.

## If something fails

| Symptom | What to do |
|---|---|
| Stage 01 refuses the bundle (*SHA-256 mismatch*, *Changed: …*) | download the zip and `SHA256SUMS` again, from the same draft release |
| *The bundle is GuildaOS X, but this checkout is Y* | `git checkout vX` |
| *built for Python 3.14, but the installer is Python 3.13* | download the 64-bit 3.14 installer |
| GuildaOS was not installed in the VM | read `guildaos-install.log`. Then, from an elevated PowerShell 7, run `C:\ProgramData\GuildaOS\setup\bundle\Install-GuildaOS.ps1 -Component Runtime,PrivSvc,Shell,Terminal,Chat,ClaudeCode` |
| The profile failed without network, or you closed the menu | connect the network and run `pwsh -File C:\ProgramData\GuildaOS\layer\provisioning\Select-GuildaProfile.ps1` |
| The menu did not show | the same; read `firstlogon-steps.log` and `firstlogon.log` |
| The ADK was missing at the end | install it and repeat only stage 10: `.\builder\New-GuildaIso.ps1 -Resume <id> -From 10` |

Each stage is described in [the builder guide](builder.md).
