# System changes with the assistant (W5)

The `guilda` assistant runs as you, without administrator rights. To change something on the machine,
it asks **GuildaPrivSvc**, a GuildaOS Windows service that:

- only makes a few kinds of change it knows;
- always refuses to touch Windows' protections;
- asks you to confirm in its own window;
- keeps every change in a journal so you can undo it.

> Try it in the test VM first ([guide](test-vm.md)).

## What it can change

| Tool | What it does | Undone by |
|---|---|---|
| `system_service` | Start or stop a service, or change how it starts (automatic, delayed, manual, disabled) | The service's previous state |
| `system_policy` | Set or remove a machine policy under `HKLM\SOFTWARE\Policies` (browsers, Office...) | The previous value. Keys the change created are removed |
| `system_package` | Install (for all users) or uninstall an app with winget, by its exact id | Uninstalling, or reinstalling the previous version |
| `system_changes` | Show recent changes and their status | — |

## What it will never do

- Stop or reconfigure Defender, the firewall, Windows Update, BitLocker, activation or Windows' core
  services. It may **start** them if they are stopped.
- Change Defender, firewall, update, SmartScreen, AppLocker, Windows Installer, Remote Desktop, root
  certificate, PowerShell or event log policies.
- Uninstall App Installer, WebView2, Edge, PowerShell, Terminal, the VC++ runtime or .NET 10.
- Touch drivers, boot, disks, accounts or passwords. T3 (critical) changes are never automated: make
  them yourself by hand.

## What a change looks like

1. You ask the assistant, for example: "set example.org as Chrome's home page".
2. The assistant asks the service for the **plan**: what is there now, what there will be, how it is
   undone, and whether a restore point will be made. The chat shows you that plan and asks
   `Allow? [y/N]`.
3. If you say yes, **Windows opens a window from the service** showing the same change. The default
   button is **No**. If you do not answer within 2 minutes, that counts as no.
4. The first change of each day makes a **restore point** first.
5. The service makes the change and checks that it took effect. Then it writes it to the journal and
   the audit log.

If something changed between the plan and your approval, the service applies nothing and says so
(`conflict`).

## Undo

```powershell
guilda undo --system --list             # system changes and their status
guilda undo --system                    # undoes the latest change still applied
guilda undo --system 20261210-090000-00001-abcdef
```

Undo also asks in the service's window. It only undoes when the system is still exactly as the change
left it. If something or someone changed it since, undo does not overwrite that.

Reinstalling an earlier version of an app only works while that version is still in winget.

## Restore points: limits

- Windows makes at most **one every 24 hours** (if there is one from today, it makes no other).
- A restore point **does not bring back your personal files**. It covers programs, drivers and system
  settings.
- If "System Protection" is off for C:, the change still goes ahead and the audit log records that
  there was no restore point.

That is why the main mechanism is the **exact undo** of each change.

## Install the service (administrator, in the VM)

```powershell
dotnet publish src/guilda-privsvc/src/Guilda.PrivSvc -c Release -r win-x64 --self-contained false -o out/privsvc
.\provisioning\privsvc\Install-GuildaPrivSvc.ps1 -SourcePath out\privsvc -Member $env:USERNAME -WhatIf
.\provisioning\privsvc\Install-GuildaPrivSvc.ps1 -SourcePath out\privsvc -Member $env:USERNAME
```

You need the .NET 10 Runtime and PowerShell 7 installed for all users (the base profile installs
both). The installer:

- creates the `GuildaUsers` group and adds you (sign out and back in);
- installs the `Microsoft.WinGet.Client` module for all users;
- copies the service to `C:\Program Files\GuildaOS\privsvc`;
- creates `C:\ProgramData\GuildaOS\privsvc`, which holds the journal and audit log and where only
  SYSTEM writes;
- registers the service with reduced privileges.

To remove it, use `-Uninstall`. Add `-RemoveData` to delete the journal too, and `-RemoveGroup` to
delete the group.

## Check the audit log

```powershell
& "C:\Program Files\GuildaOS\privsvc\GuildaPrivSvc.exe" --verify-audit
```

Each line of the log carries the hash of the line before it. If anyone edits, deletes or reorders
lines, the command reports the line where the chain breaks.
