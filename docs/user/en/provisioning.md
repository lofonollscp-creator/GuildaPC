# Applying the GuildaOS layer (`base` profile, W1)

Requirements: a fresh Windows 11 (Pro, Enterprise or Education), PowerShell 7 and a copy of this
repository. **Try it in the test VM first** ([guide](test-vm.md)).

```powershell
.\provisioning\Invoke-GuildaProvision.ps1 -Profile base -WhatIf   # preview, no changes
.\provisioning\Invoke-GuildaProvision.ps1 -Profile base           # apply (elevated PowerShell 7)
.\provisioning\Invoke-GuildaProvision.ps1 -ListRuns
.\provisioning\Invoke-GuildaProvision.ps1 -Undo [-RunId <id>]     # revert from the journal
```

Apply creates a restore point (best effort; Windows allows one per 24 h), records every previous
value in `%ProgramData%\GuildaOS\provision\runs\<id>\journal.json` plus `reg export` backups,
applies, and verifies each registry write. User settings go to the current user **and** the Default
user profile. A second run reports *Nothing to change*. Removed Appx packages are not restored by
undo; reinstall them from the Microsoft Store.

The profile covers: language packs (es-ES, ca-ES, en-US); privacy (minimum diagnostic data, no
advertising ID, tips, suggestions, activity history, web search or Widgets); Recall unavailable and
Copilot removed (official policies plus app removal); a conservative, Store-reinstallable debloat
list; Explorer defaults; dark mode; Windows Update active hours with no auto-restart while signed
in; wallpaper and OEM branding. The lock screen image is set only on Enterprise/Education, because
Pro has no supported non-MDM method.

It **never** touches Defender, Firewall, UAC, SmartScreen, BitLocker, Secure Boot, VBS/HVCI or
Windows Update itself.

## Unattended install (optional, VM)

```powershell
.\provisioning\unattend\New-GuildaUnattend.ps1 -UserName guilda -ImageName 'Windows 11 Enterprise Evaluation' -DiskMode WipeDisk0 -ConfirmWipeDisk0
```

This writes `out\autounattend.xml` (es-ES, Spanish keyboard, Madrid time zone, local admin
account). The password is prompted and stored Base64-encoded, **which is not encryption**, so delete
the file after use. `WipeDisk0` erases disk 0 and is meant for VMs only. Whether `LocalAccounts`
still works on 26H2 is the first thing to confirm in the VM.
