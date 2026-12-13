# Can this PC run GuildaOS?

GuildaOS is official Windows 11 with a layer on top. Whatever Windows 11 needs, GuildaOS needs too, plus a
minimum of its own so that the assistant and the applications run comfortably.

## Requirements

| | Windows 11 (Microsoft's minimum) | GuildaOS (minimum) | For the `full` profile |
|---|---|---|---|
| Processor | 64-bit, 2 cores, on the Windows 11 list | **4 cores**, x64 | 4 cores or more, virtualization on |
| Memory | 4 GB | **8 GB** | **16 GB** |
| Disk | 64 GB | **128 GB**, SSD preferred | 256 GB SSD |
| Firmware | UEFI, Secure Boot capable | same | same |
| TPM | 2.0 | same | same |

GuildaOS only has an **x64** release: it does not run on ARM PCs (Snapdragon). It does not bypass the
Windows 11 requirements or activation either.

## Which profile suits which PC

At the first sign-in, a menu lets you choose the profile and marks the one suggested for that PC:

| PC | Suggested profile | What it has |
|---|---|---|
| 16 GB or more, 4 cores, 128 GB, virtualization | `full` | everything: browsers, Microsoft 365, development, WSL2, Hyper-V |
| 8 to 16 GB | `standard` | browsers and office, no development tools |
| 8 GB with 2 cores or a small disk | `lite` | the essentials: PowerShell 7, PowerToys, Git, 7-Zip, KeePassXC, VLC, Claude Desktop |
| under 8 GB | `base` | GuildaOS and the privacy layer, no applications |

The menu also offers `business` (a work PC: `standard` + Teams, Windows Update without surprises) and
`gaming` (`lite` + Steam). They need 8 GB, like `standard`. The menu does not suggest them on its own: that
depends on what the PC is for, not on its hardware. More in [performance](performance.md).

You can choose another one. If it is heavier than the suggestion, the menu warns that it will be slow.
With `0` nothing is applied; you can choose later with:

```powershell
pwsh -File "$env:ProgramData\GuildaOS\layer\provisioning\Select-GuildaProfile.ps1"
```

If you build the ISO with `-Profile standard` (or any other), there is no menu and that profile is applied.

## Check a PC

From the repository, in an **elevated** PowerShell 7. Run it on the **PC you will install** (before
building its ISO), and on the PC that will host the test VM:

```powershell
.\provisioning\hardware\Test-GuildaHardware.ps1
```

It only reads: it changes nothing on the PC. Without elevation, the TPM, Secure Boot and BitLocker show
as unknown. Each item gets a status:

| Status | Meaning |
|---|---|
| **Ok** | fine |
| **Info** | worth knowing |
| **Warn** | it works with a cost, or needs a step first |
| **Fail** | it cannot be installed as is |

At the end it gives the suggested profile, and how much memory to give the test VM if that PC hosts it.
`-OutFile D:\hardware.json` also saves it as JSON.

### The most common warnings

| Warning | What to do |
|---|---|
| **Intel RST/VMD controller** (recent Intel laptops) | Setup may not see the disk. Download the *Intel Rapid Storage Technology* (or *VMD*) driver from the PC maker's website, extract it into `builder\drivers` and build the ISO with `-DriverPath builder\drivers` ([builder](builder.md)). |
| **Wi-Fi only** | The profiles install software from the internet at the first sign-in. If there is no Wi-Fi after installing, add the maker's Wi-Fi driver to `builder\drivers`, or use a USB Ethernet adapter. GuildaOS is installed without a network anyway; the profile can be run again later. |
| **Firmware licence: Home** | The ISO installs Windows 11 Pro, which does not activate with a Home key. Build the ISO with `-ImageName 'Windows 11 Home'` (no Hyper-V or Windows Sandbox: the profiles skip them) or buy a Pro licence. |
| **The 2023 Secure Boot certificate is missing** | 2026 media may give *Secure Boot violation*. Before installing, run Windows Update and the maker's firmware updates, then check again. Do not turn Secure Boot off. |
| **BitLocker on** | Before reinstalling, save the recovery key outside the PC (Microsoft account, paper or USB). |
| **Virtualization off** | Turn it on (Intel VT-x or AMD-V) in the UEFI settings. Without it there is no WSL2, Hyper-V or Windows Sandbox, and the menu does not suggest `full`. |
| **Virtualization-based security on** | Good, leave it on. It only affects VMware and VirtualBox: no nested virtualization inside their VMs ([VMware](vmware-vm.md)). |

## The PC that hosts the test VM

The VM gets **half the PC's memory**, between 4 and 16 GB, and at most half the cores:

| PC memory | VM memory | Profiles you can test comfortably |
|---|---|---|
| 8 GB | 4 GB | `base` or `lite` |
| 16 GB | 8 GB | all of them; `full` is somewhat slow |
| 32 GB or more | 16 GB | all of them |

Before starting the VM, close what you do not need: a browser with many tabs can take several GB.

## Example: a laptop with an Intel Core Ultra 5 125U and 16 GB

This is the project owner's PC (December 2026). Task Manager shows 12 cores and 14 logical processors,
16 GB (15.3 usable), an NVMe SSD, virtualization enabled and VMware already installed.

- **The processor:** [Microsoft's list](https://learn.microsoft.com/windows-hardware/design/minimum/supported/windows-11-supported-intel-processors)
  does not name it by model. It has a *Core Processors (Series 1)* row, and says that new processors that
  meet the same principles are considered supported. The laptop already runs Windows 11, and Setup checks
  again.
- **Installing GuildaOS on it:** it meets the minimum, and what `full` needs. Before building its ISO, run
  `Test-GuildaHardware.ps1` elevated to confirm the TPM, Secure Boot with the 2023 certificate, the
  firmware licence and, above all, whether it uses **Intel VMD** (common on Core Ultra laptops). If that
  warning shows, this PC's ISO needs the maker's RST driver.
- **As the test VM's host:** give the VM **8 GB** (not 16) and **4 cores**. With 11.5 GB already in use
  before starting it, close applications first. If Windows has *Memory integrity* on (the usual case on
  these laptops), VMware has no nested virtualization: test the `full` profile's Hyper-V and WSL2 on the
  Hyper-V VM.
- **Simpler PCs:** with 8 GB and 4 cores the menu suggests `standard`; with less, `lite` or `base`.
