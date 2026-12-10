# Your own changes to GuildaOS: local packages (W9)

GuildaOS lets you, or the assistant, change the system in a way that survives updates and can travel
into a new installation ISO. Every change lives in a **local package**:

- a provisioning profile (`package.psd1`): settings, plus the shipped settings you want to replace;
- optionally, a **PowerShell module** with your own functions;
- optionally, data files (`files\…`): text, JSON, images. Scripts and programs are not allowed here.

> Try everything in the test VM first ([guide](test-vm.md)).

## 1. Where they live

| Place | What | Who writes it |
|---|---|---|
| `%USERPROFILE%\guildaos-local\packages\Guilda.Local.<Name>\` | Your packages, in a **git repository**. Every change is one commit. | You, or the assistant with your permission |
| `%ProgramData%\GuildaOS\overlay\packages\` | Packages applied to this PC. Updates never overwrite them. | Only GuildaPrivSvc, after you confirm |
| `%ProgramData%\GuildaOS\builds\out\` | The ISOs you build | Only GuildaPrivSvc |

Start the repository once:

```powershell
guilda local init
```

The command also adds the packages folder to your `PSModulePath`, so a module you write is available in
every **new** terminal.

## 2. Making a change with the assistant

Ask in plain words, for example: *"add a function `Get-DiskReport` that shows free space on each
drive"*. The assistant:

1. writes the module, after **always asking you first**, whatever autonomy profile you use;
2. validates the package: format, settings, and a scan for forbidden commands. The scan never runs the
   code;
3. commits the change in the repository.

In a new terminal the function is already there: `Get-DiskReport`.

Useful commands:

```powershell
guilda local list                             # your packages and their files
guilda local validate Guilda.Local.MyTools    # check one
guilda local history                          # the latest commits
guilda local undo 1a2b3c4d5e6f                # undo one commit (git revert)
guilda local delete Guilda.Local.MyTools      # delete a package (undo brings it back)
```

### What a module may not do

GuildaOS refuses a module that tries to:

- touch Defender, the firewall, SmartScreen, BitLocker, boot, disks, accounts or permissions;
- run other code: `Invoke-Expression`, `Add-Type`, downloads, `cmd`, `msiexec`, other PowerShell
  processes, and so on;
- elevate with `Start-Process -Verb RunAs`.

This check is a safety net, not a sandbox. A module runs with **your** rights. Read what the assistant
writes; the git history shows every change.

## 3. Applying a package to the whole PC

```powershell
guilda local apply Guilda.Local.MyTools      # copy it to the overlay (Windows asks to confirm)
```

Then, from an elevated PowerShell 7:

```powershell
.\provisioning\Invoke-GuildaProvision.ps1 -LocalPackage Guilda.Local.MyTools -WhatIf   # preview
.\provisioning\Invoke-GuildaProvision.ps1 -LocalPackage Guilda.Local.MyTools
.\provisioning\Invoke-GuildaProvision.ps1 -Undo                                        # back out
```

When you apply a package, its module is installed for all users. To take the package out of the
overlay:

```powershell
guilda local unapply Guilda.Local.MyTools
```

## 4. Replacing a shipped setting (overrides)

A package can include a shipped profile and replace one of its settings by `Id`:

```powershell
@{
    Name        = 'Guilda.Local.MyTools'
    Version     = '1.0.0'
    Description = 'My tweaks'
    Includes    = @('base')
    Overrides   = @('privacy.tips')
    Settings    = @(
        @{ Id = 'privacy.tips'; Type = 'Registry'; Hive = 'User'; Path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
           Name = 'SubscribedContent-338389Enabled'; Kind = 'DWord'; Value = 1; Description = 'I want the tips back.' }
        @{ Id = 'local.mytools.note'; Type = 'File'; Description = 'A note'; Source = 'files/note.txt'; Destination = '{GuildaData}\local\note.txt' }
    )
}
```

Your own settings must be named `local.<name>.*`.

GuildaOS **never merges** your setting with the shipped one. Each time you apply the package, it prints
both:

```text
Override privacy.tips: shipped Hive="User"; Id="privacy.tips"; Kind="DWord"; Name="SubscribedContent-338389Enabled"; …; Value=0
           local   Hive="User"; Id="privacy.tips"; Kind="DWord"; Name="SubscribedContent-338389Enabled"; …; Value=1
```

So after an update you can see whether the shipped setting changed and decide whether to keep yours. The
assistant can read that difference and propose a change; it will ask you first.

## 5. Building an ISO with your packages

You need the **official** Windows 11 ISO, on a local drive. Its hash must be in GuildaOS's list.

```powershell
guilda local build Guilda.Local.MyTools --iso D:\iso\Win11_26H2_Spanish_x64.iso --edition "Windows 11 Pro"
guilda local build-status        # stage and last lines of the log
guilda local build-cancel        # stop it (the work image is discarded)
```

- Windows asks you to confirm, showing the ISO, the edition and the packages.
- Packages must be applied first (`guilda local apply`). The build uses the overlay copy.
- Only one build runs at a time. It takes a while, because DISM services the image.
- The ISO ends up in `%ProgramData%\GuildaOS\builds\out\`.
- These ISOs **have no automatic installation**. Windows Setup asks you everything as usual. Nothing
  erases a disk on its own.
- After installing, apply your packages, which travelled in `%ProgramData%\GuildaOS\layer\local`:
  `Invoke-GuildaProvision.ps1 -LocalPackage Guilda.Local.MyTools`.

The ISO is for you: do not publish it (it contains Windows).

## 6. Limits

- Names: `Guilda.Local.` followed by a capital letter and letters or digits, up to 40 characters.
- Up to 64 files, 256 KiB per file and 512 KiB per package.
- The assistant cannot change the shipped GuildaOS files, its own policy or GuildaPrivSvc. It only
  works in `packages\`.

Design and reasons: [ADR-0018](../../decisions/0018-self-modification.md).
