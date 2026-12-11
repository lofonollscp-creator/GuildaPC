# ⚠️ Verification log — hardware check and profile menu (2026-12-11, ADR-0021 amendment)

Status: ✅ verified · 🟡 partially verified · ⏳ to check on Windows or in a VM · ⛔ could not check here.

| Item | Finding | Status | Where |
|---|---|---|---|
| Windows 11 minimum | 1 GHz, 2 or more cores, 64-bit; 4 GB; 64 GB; "UEFI, Secure Boot capable"; TPM 2.0; DirectX 12 / WDDM 2.0; 720p display. | ✅ (learn.microsoft.com, *windows/whats-new/windows-11-requirements*, updated 2026-07-21) | `Guilda.Hardware.psm1`, compatibility guide |
| Intel Core Ultra 5 125U on the Windows 11 CPU list | Not listed by model. The list has an Intel "Core Processors (Series 1)" row, and says that new processors which "meet the same principles will be considered as supported, even if not explicitly listed". The owner's laptop already runs Windows 11, and Setup checks again. | 🟡 (learn.microsoft.com, *windows-11-supported-intel-processors*, updated 2025-10-30) | compatibility guide |
| FirstLogonCommands timing | "run after logon, prior to showing the desktop", and they now start together like AsynchronousCommand. The page says nothing about RunOnce. The menu therefore opens at once if Explorer is already running in the session, and through HKCU RunOnce otherwise. | ✅ the text · ⏳ which path is taken, in the VM | `Select-GuildaProfile.ps1 -Register` |
| `Win32_DeviceGuard.VirtualizationBasedSecurityStatus = 2` means running (namespace `root\Microsoft\Windows\DeviceGuard`) | From memory. The learn.microsoft.com page tried returned 404. | ⏳ on Windows | `Get-GuildaHardwareInventory` |
| `SoftwareLicensingService.OA3xOriginalProductKeyDescription` gives the firmware key's edition (e.g. "[4.0] Professional OEM:DM", "Core" for Home) | From memory. The page tried returned 404. Only that property is requested (`-Property`); the key itself is never read. | ⏳ on Windows | licence check |
| `Win32_Tpm` needs elevation; `SpecVersion` starts with "2.0" | From memory: it is in `root\cimv2\Security\MicrosoftTpm`, and without elevation the check says "unknown, run elevated". | ⏳ on Windows | TPM check |
| The Secure Boot db check | `Get-SecureBootUEFI -Name db` with "Windows UEFI CA 2023" in its bytes, as in the VMware log. | 🟡 (see `2026-12-vmware.md`) · ⏳ | `ca2023` |
| Intel VMD/RST controllers | Matched by name (`VMD`, `Rapid Storage`, `RST`) among the SCSIAdapter/HDC PnP devices. Recent Intel laptops often ship with VMD on, and then Setup needs the maker's driver. | 🟡 (known behaviour, from memory) · ⏳ on the owner's laptop | `storage` |
| Memory thresholds | Installed memory is compared at 90 %, because Windows shows 15.3 GB for 16 GB (the owner's Task Manager). | ✅ (the owner's screenshot) | `Get-GuildaProfileRecommendation` |
| The whole check, the suggestion and the menu | Tested with inventories of real kinds of PC: the owner's laptop, 8 GB, 4 GB, legacy BIOS, no TPM, TPM 1.2, ARM64, HDD, VMD, a Home key and Wi-Fi only. | ✅ (Pester, `Guilda.Hardware.Tests.ps1`) | `tests/unit/provisioning` |
| The real thing | `Test-GuildaHardware.ps1` elevated on the owner's laptop; the menu at the first sign-in of the VM ISO. | ⏳ the owner | [guide](../user/en/compatibility.md) |
