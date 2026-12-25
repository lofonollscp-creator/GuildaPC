# Performance, business and gaming (W11)

> More tools (security, backups, apps, several PCs, network, local AI): [pc-tools.md](pc-tools.md).

Tools that keep a PC quick without risky tricks. Everything that changes something can be undone, and
nothing touches Defender, the firewall, Windows Update, VBS/Memory Integrity, Secure Boot or Windows
services. The decisions are in [ADR-0022](../../decisions/0022-performance-and-roles.md).

**Try it in the VM first** ([guide](test-vm.md)).

Each tool can be used three ways:

- with the `guilda` CLI (if GuildaOS is installed);
- by asking the assistant ("why is my PC slow?", "take Spotify out of startup");
- with the script, from the repository:
  `.\provisioning\performance\Invoke-GuildaPerformance.ps1 <command>`.

`--json` (or `-Json` with the script) prints JSON.

## Health report: `guilda health`

```powershell
guilda health
```

Read-only. It looks at the boot (how long it took and what slowed it), startup apps, memory, disks, days
since the last restart, a pending reboot, the stability index, crashing apps, the power plan and the
last update. Each item is **Ok**, **Info** or **Warn**, with advice and, where useful, the Settings page
that fixes it.

The boot time and the stability index are only visible from an **elevated PowerShell**; without it they
show as "not recorded".

## Startup apps: `guilda startup`

This is what speeds up a PC most: each app that starts with Windows uses memory and delays the desktop.

```powershell
guilda startup                         # list, on and off
guilda startup disable Spotify         # turn it off
guilda startup enable Spotify          # turn it back on
guilda startup changes                 # the changes made
guilda startup undo                    # undo the last one
guilda startup undo --id 1a2b3c4d      # undo a given one
```

- It works like **Settings > Apps > Startup**: the app stays installed and its entry is not deleted,
  only marked as off. Settings shows the same state.
- Before anything changes, what was there is saved in `%LOCALAPPDATA%\GuildaOS\startup-journal.json`, and
  `undo` puts it back exactly.
- **Windows Security** entries cannot be turned off.
- Apps for **all users** (marked so in the list) need an elevated PowerShell.
- If two entries share a name, add `--location` (`UserRun`, `MachineRun`, `MachineRun32`, `UserFolder`,
  `CommonFolder`), as shown in the list.

## Game session: `guilda gamemode`

```powershell
guilda gamemode on        # before playing
guilda gamemode status
guilda gamemode off       # afterwards: puts things back
```

`on` does three things, and `off` undoes the ones it did:

1. Switches to the **High performance** plan, if the PC has one. Many laptops only have *Balanced*; then
   nothing changes and it says so. Use the **power mode** in Settings > System > Power instead (`start
   ms-settings:powersleep`): there is no documented way to change it from a command.
2. **Pauses OneDrive**, which stops syncing while you play.
3. **Asks the apps you choose to close.** It never kills them: if one has unsaved work, it will ask you.
   List them in `%LOCALAPPDATA%\GuildaOS\gamemode.json`:

```json
{ "CloseApps": ["Teams", "chrome"], "PowerPlan": true, "PauseOneDrive": true }
```

Explorer, Windows Security, system processes and GuildaOS are never closed, even if listed. Windows'
own **Game Mode** is something else, and it is on by default: `start ms-settings:gaming-gamemode`.

## Measuring a game: `guilda bench`

It records frame times with **PresentMon** (by Intel, MIT licence) and compares with the previous run, so
you know whether a change (driver, game setting, game session) really helped.

```powershell
guilda bench --process game.exe --seconds 60 --label before
# change something
guilda bench --process game.exe --seconds 60 --label after
guilda bench --list
```

- Start the game first and play **the same scene** both times.
- It gives the average and median FPS, the **1 % low** and **0.1 % low** (the stutters you feel) and the
  frame time. A change under 3 % is shown as noise.
- The first time, it downloads PresentMon 2.6.1 to `%LOCALAPPDATA%\GuildaOS\tools\PresentMon` and checks
  its SHA-256 and Intel's signature. If either is wrong, it deletes the file and stops.
- PresentMon needs an **elevated PowerShell**, or your account in the *Performance Log Users* group. To
  avoid elevating, once, in an elevated PowerShell:

```powershell
Add-LocalGroupMember -SID 'S-1-5-32-559' -Member $env:USERNAME   # then sign out and in again
```

Results stay in `%LOCALAPPDATA%\GuildaOS\bench`.

## Hardware advice for games: `guilda gaming`

Read-only advice:

- the **graphics card** and the age of its driver (a warning past 6 months), with the maker's app:
  Intel has a winget package; NVIDIA and AMD get a link to their site;
- on a laptop with **two GPUs**, how to pick the strong one per game
  (`start ms-settings:display-advancedgraphics`);
- **memory**: one module runs in single channel, and a second matching module often helps integrated
  graphics a lot;
- whether you are **on battery** (slower);
- **VBS / Memory Integrity**: in some games it costs a little performance. It explains what it protects.
  GuildaOS **never turns it off**: if you decide to, it is in Windows Security > Device security, and it is
  your call;
- Windows' **Game Mode**.

## New profiles

Apply them like the others ([software](software.md)), or pick them in the first sign-in menu.

| Profile | What it has |
|---|---|
| `maintenance` | **Storage Sense** on by policy, with temporary-file cleanup. Included by `lite`, `standard`, `full`, `business` and `gaming` |
| `business` | `standard` (browsers, Microsoft 365, PDF) + **Teams** + maintenance. **New Windows versions** wait 30 days; security updates are not delayed. Optional: Bitwarden, WireGuard, OpenVPN |
| `gaming` | `lite` + **Steam** + maintenance. Optional: Epic Games, GOG Galaxy, Discord, Intel Driver & Support Assistant |

```powershell
.\provisioning\Invoke-GuildaProvision.ps1 -Profile business -WhatIf
.\provisioning\Invoke-GuildaProvision.ps1 -Profile gaming -IncludeOptional gaming.discord
```

The Windows Update deferral and the Storage Sense policy need Windows **Pro, Enterprise or
Education**; on Home they are skipped. Settings will say "Some settings are managed by your
organization": this is why.

Active hours (8 to 23) and no restart while someone is signed in were already in `base`.

## Copying a PC's setup to others

On the PC that is already set up the way you want, from the repository:

```powershell
.\provisioning\local\Export-GuildaMachineProfile.ps1 -Name Office -WhatIf    # what it would write
.\provisioning\local\Export-GuildaMachineProfile.ps1 -Name Office            # ~\guildaos-local\Guilda.Local.Office
```

It uses `winget export` and makes a [local package](local-packages.md) with the winget-repository apps
that the base profile does not already install (`-Includes standard` by default; `business`,
`gaming`…). The checker runs on it before the script ends. Review `package.psd1`, remove what you do not
want and, on the other PC:

```powershell
.\provisioning\Invoke-GuildaProvision.ps1 -LocalPackage Guilda.Local.Office -LocalRoot D:\guildaos-local -WhatIf
.\provisioning\Invoke-GuildaProvision.ps1 -LocalPackage Guilda.Local.Office -LocalRoot D:\guildaos-local
```

Only programs are copied, not data or accounts. Microsoft Store apps and apps installed by hand are not
exported.

## What GuildaOS does not do (and why)

Many "optimizers" do these. GuildaOS does not, because they gain almost nothing or remove protection:

- disable Windows services or indexing;
- turn off Defender, VBS/Memory Integrity or the Spectre/Meltdown mitigations;
- write undocumented registry values for the GPU or games;
- hand-made "ultimate" power plans;
- kill processes.

## Acceptance list (in the VM)

- [ ] `guilda health` with and without elevation: the boot time shows when elevated.
- [ ] `guilda startup disable <app>`: Settings > Startup shows it off; after signing out it does not
      start; `guilda startup undo` restores it.
- [ ] `guilda gamemode on` / `off`: the plan and OneDrive are back as before.
- [ ] `guilda bench` on a game (or a 3D demo) for 30 s; the second run shows the comparison.
- [ ] `guilda gaming` on the physical PC (a VM has no real GPU).
- [ ] `business` and `gaming` profiles with `-WhatIf`, then applied.
- [ ] `Export-GuildaMachineProfile.ps1` on a set-up PC, and the package applied on a clean VM.
