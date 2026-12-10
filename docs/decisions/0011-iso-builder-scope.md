# ADR-0011: ISO builder (W3) scope

- **Status:** accepted (owner, 2026-12-10)
- **Date:** 2026-12-10
- **Milestone:** W3

## Decisions

| Topic | Decision | Why |
|---|---|---|
| ISO tool | **Windows ADK, "Deployment Tools" feature only** (`oscdimg`), hybrid BIOS (`etfsboot.com`) + UEFI (`efisys.bin`) | Microsoft's documented path for hybrid ISOs. IMAPI2 avoided: less documented for dual boot entries |
| Updates (stage 04) | **Integrate the latest cumulative update and the .NET update** from the Microsoft Update Catalog. URLs and SHA-256 live in a manifest (`builder/manifests/updates.json`); every `.msu` must also carry a valid Microsoft signature. Applied with DISM in the current checkpoint-cumulative-update order | The installed system starts up to date |
| Debloat (stage 05) | **Conservative**: remove from the image the same Store-reinstallable Appx packages as the `base` profile (`Remove-AppxProvisionedPackage -Path`). Never servicing, Windows Update, Defender or WebView2 | Same result as provisioning, earlier |
| Cleanup (stage 08) | `DISM /Cleanup-Image /StartComponentCleanup` **without `/ResetBase`** | Integrated updates stay uninstallable |
| `experimental` profile | Not in W3 | Spec 16.2 keeps it opt-in and VM-only; revisit later |
| Target | **VM only for now**. `builder/drivers/` is prepared but empty; the physical-PC guide and checklist (spec 16.7) stay generic until the owner gives the hardware details | Spec 16.7: ask about the PC before generating anything for it |
| Boot manager | **Never modified**: the media keep Microsoft's signed boot files (2023 CA transition, ADR-0006) | Secure Boot |
| Output | Local only, never published (ADR-0002) | Licence |

## Open items to verify while building

- Current servicing order for checkpoint cumulative updates and the .NET update (spec 9.4 ⚠️).
- Which ADK release matches 26H2 and whether `oscdimg` changed with the 2023-signed boot media.
