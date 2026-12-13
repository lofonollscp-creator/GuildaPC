# ADR-0022: Performance tools, and business and gaming profiles (W11)

- **Status:** proposed (owner's request of 2026-12-13, "do them all"; acceptance after the VM checks)
- **Date:** 2026-12-13
- **Milestone:** W11

## Context

After rc.2 the owner asked for a Windows that is "as agile as possible", first for business efficiency
and then with tools to get more out of the hardware in games. I proposed eleven points: seven for business
(E1–E7) and four for gaming (G1–G4). The owner asked for all of them.

The hard rules still apply (CLAUDE.md, spec §3.5). Many "Windows optimizers" on the internet disable
services, Defender, Spectre mitigations or VBS, or write undocumented registry values. GuildaOS does
none of that. This ADR records what was done instead, and why.

## Decisions

### What each point became

| Point | What was built | Where |
|---|---|---|
| E1 health report | `guilda health`: boot time and what slowed it, startup apps, memory, commit, disks, uptime, pending reboot, stability index, crashing apps, power plan, last update. **Read-only.** Each item has a status (Ok, Info, Warn) and advice. | `Get-GuildaHealthInventory`, `Get-GuildaHealthCheck` |
| E2 startup apps | `guilda startup list/disable/enable/undo/changes`. Turns an app off the way Settings > Apps > Startup does, through the `StartupApproved` values. The Run entry is never deleted. Every change is journalled before it is written and can be undone. | `Set-GuildaStartupItem`, `Undo-GuildaStartupChange` |
| E3 energy | There is no documented way to set the power mode slider (below). GuildaOS gives advice in `guilda health` and `guilda gaming`, and the game session switches the power *plan* with `powercfg /setactive` and restores it. | `Start-GuildaGameMode` |
| E4 business profile | `business`: base, essentials, web, office, maintenance, Teams; optional Bitwarden, WireGuard, OpenVPN. | `provisioning/profiles/business.psd1` |
| E5 updates without surprises | `business` defers *feature* updates by 30 days (Windows Update for Business). Quality and security updates are not deferred. Active hours (8–23) and no automatic restart while someone is signed in were already in `base`. | `business.psd1`, `base.psd1` |
| E6 copy a PC's setup | `Export-GuildaMachineProfile.ps1` turns `winget export` into a local package (ADR-0018) that another PC applies with `Invoke-GuildaProvision -LocalPackage`. | `provisioning/local/` |
| E7 maintenance | `maintenance`: Storage Sense on, with temporary-file cleanup, by policy. Included by `lite`, `standard`, `full`, `business` and `gaming`. | `maintenance.psd1` |
| G1 gaming profile | `gaming`: base, essentials, maintenance, Steam; optional Epic, GOG, Discord, Intel Driver & Support Assistant. | `gaming.psd1` |
| G2 game session | `guilda gamemode on/off/status`: High performance plan if the PC has it, OneDrive paused, the apps you list asked to close. `off` restores what `on` changed. | `Start-/Stop-GuildaGameMode` |
| G3 benchmark | `guilda bench --process game.exe`: frame times with PresentMon, average FPS, 1 % and 0.1 % lows, compared with the previous run. | `Measure-GuildaGamePerformance` |
| G4 hardware advice | `guilda gaming`: GPU and driver age, the maker's app, hybrid graphics, memory channels, power source, VBS explained, Game Mode. **Read-only.** | `Get-GuildaGamingAdvice` |

All of it is in `provisioning/performance/` (PowerShell, testable on Linux with mocks) and is reached in
three ways: the script `Invoke-GuildaPerformance.ps1`, the `guilda` CLI, and the assistant (tools
`pc_health`, `startup_apps`, `startup_app_set`, `game_session`, `game_session_status`, `gaming_advice`).

### Only documented mechanisms

- **Power mode slider:** Microsoft documents `powercfg /setactive` and `/list`, and that the slider only
  exists with plans derived from Balanced. I found no documented command or API that moves the slider.
  So GuildaOS switches *plans* (only to High performance, and only if it exists) and opens
  `ms-settings:powersleep` for the slider.
- **Gaming registry values** (hardware-accelerated GPU scheduling, per-app GPU preference, DirectX user
  settings) are not documented as registry values. They are **not written**. `guilda gaming` opens the
  Settings page instead (`ms-settings:display-advancedgraphics`, `ms-settings:gaming-gamemode`).
- **StartupApproved** is what Settings uses, but Microsoft does not document its format. The format
  used (12 bytes, first byte 0x02 on / 0x03 off, then a FILETIME) is widely described and is checked in
  the VM (⏳). It is the least risky choice: the Run entry stays, Settings shows the same state, and
  undo writes back the exact bytes that were there.
- **Windows Update:** only the documented Windows Update for Business values (`DeferFeatureUpdates`,
  `DeferFeatureUpdatesPeriodInDays`). The cadence of Storage Sense is not set, because I could not verify
  the value name.

### Never

- No service is stopped, disabled or set to manual. No process is killed: the game session calls
  `CloseMainWindow`, which the app can refuse. A never-close list protects the shell, security and
  GuildaOS processes.
- Defender, the firewall, Windows Update, VBS/HVCI (Memory Integrity), Secure Boot, the boot
  configuration and CPU mitigations are never touched. `guilda gaming` **explains** what VBS costs in some
  games and says that it is the user's choice in Windows Security. GuildaOS does not turn it off, and the
  assistant has no tool that could.
- Windows Security's own startup entries (`SecurityHealth` and similar) cannot be turned off.

### Thresholds of the health report

Picked to be useful, not alarming. The numbers are in `Get-GuildaHealthCheck` and in the tests.

| Item | Info | Warn |
|---|---|---|
| Boot time (event 100) | > 30 s | > 60 s |
| Startup apps on | > 8 | > 15 |
| Free memory | — | < 15 % |
| Commit charge | — | > 90 % of the limit |
| Free disk | < 20 % | < 10 % |
| Uptime | ≥ 14 days | — |
| Pending reboot | — | yes |
| Stability index | < 8 | < 5 |
| Last update installed | — | > 45 days ago |

### PresentMon

- Intel's PresentMon (MIT licence) is not in the release bundle. `guilda bench` downloads it the first
  time, to `%LOCALAPPDATA%\GuildaOS\tools\PresentMon`.
- The download is pinned in `provisioning/performance/presentmon.psd1`: version 2.6.1, its SHA-256 and
  the expected Authenticode signer (Intel Corporation). A different hash or signer stops the bench and
  deletes the file.
- PresentMon needs an administrator or membership of the *Performance Log Users* group. GuildaOS does
  not add the user to the group; the guide explains how.
- Results (CSV and JSON) stay in `%LOCALAPPDATA%\GuildaOS\bench`. A change under 3 % is shown as noise.

### The assistant

- `pc_health`, `startup_apps`, `gaming_advice` and `game_session_status` are T0 (read-only). Their output
  is marked untrusted, because app names and paths come from the PC.
- `startup_app_set` and `game_session` are T1: the user sees a preview and confirms. They run as the
  user, not through GuildaPrivSvc: they only write the user's own `StartupApproved` values and journal.
  Changing an all-users startup entry needs an elevated prompt, which the tool cannot get.
- The bench is not an assistant tool. It runs for a minute and may need elevation, so it stays a
  command the user runs.

### The first sign-in menu

The menu now has six profiles: base, lite, standard, full, business, gaming. `business` and `gaming` ask
for 8 GB, like `standard`. The suggested profile is still worked out from the hardware alone; the menu
does not guess whether a PC is for work or for games.

## Consequences

- A PC can be made faster in the ways that matter most (fewer startup apps, enough memory, free disk,
  up to date), and every change can be undone.
- Some popular "tweaks" are missing on purpose. The docs say which ones and why.
- `StartupApproved`, event 100 and the OneDrive switches need the VM checks listed in
  [the verification log](../verification/2026-12-w11.md) before 1.0.0.

## Alternatives rejected

- **Delete Run entries** to turn apps off: hard to undo, and Settings would no longer show the app.
- **Task Scheduler** for maintenance: Storage Sense already does it, by policy, and shows in Settings.
- **A custom "Ultimate performance" plan** (`powercfg /duplicatescheme`): it changes little on modern
  CPUs, uses more power, and leaves a plan behind. The game session only uses plans that already exist.
- **Bundling PresentMon:** it would make every release depend on a third-party binary most users never
  run.
