---
name: guilda-rebuild-iso
description: Rebuild the GuildaOS installation ISO from an official Windows 11 ISO with the GuildaOS builder, and test it in a VM. Use when the owner asks to rebuild, update or customise the GuildaOS image.
---
<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Rebuilding the GuildaOS ISO

Work in the GuildaOS source (`%USERPROFILE%\guildaos`) and follow its `CLAUDE.md` and
`docs/user/en/builder.md`. In short:

1. The owner supplies an **official** Windows 11 ISO. Check its SHA-256 against
   `builder/manifests/iso-hashes.json`. Never download Windows from unofficial sites.
2. Preview with `-WhatIf`, then build with `builder/New-GuildaIso.ps1` from an elevated PowerShell 7.
   The builder needs administrator rights for DISM; ask the owner to run it if you are not elevated.
3. **Test the new ISO in a VM** (`tools/vm/`) before any physical PC.
4. Never commit or publish ISOs, WIMs or VM disks, and never put API keys or passwords in the image.

The builder never removes servicing, Windows Update, Defender or WebView2, and never changes the
signed boot manager. Do not add stages that do.
