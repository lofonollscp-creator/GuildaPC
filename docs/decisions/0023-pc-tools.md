# ADR-0023: PC tools for security, backups, app updates, several PCs, network and local AI (W12)

- **Status:** proposed (owner's request of 2026-12-25, "more improvements", all eight options chosen;
  acceptance after the VM checks)
- **Date:** 2026-12-25
- **Milestone:** W12

## Context

After W11 (ADR-0022) the owner asked for more. I offered four business options (a security audit,
backups, app updates and a report for several PCs) and four performance options (a PC panel in the shell,
a weekly health notice, network latency and encrypted DNS, and local AI sized to the GPU). The owner chose
all eight.

The hard rules still apply (CLAUDE.md, spec §3.5). A security audit is useless if it can switch a
protection off, and a "backup" that deletes files at the destination is not a backup. This ADR records
how each tool avoids that.

## Decisions

### What each option became

| Option | What was built | Where |
|---|---|---|
| Security audit | `guilda security`: antivirus and how old its signatures are, tamper protection, firewall profiles, BitLocker, Secure Boot, TPM, memory integrity, UAC, SmartScreen, how many administrators there are and whether you work as one, Remote Desktop and NLA, SMB 1.0, the guest account, the last update. **Read-only.** Each line says how *you* turn a missing protection on. What only an administrator can see says so instead of guessing. | `Guilda.Security.psm1` |
| Backups | `guilda backup set/run/restore/status`: your folders, by default Documents, Desktop, Pictures, Videos and Music, go to an external drive or a network folder with `robocopy`. **Nothing is ever deleted at the destination** (no `/MIR`, no `/PURGE`). A second `/L` pass checks the copy. A restore goes to a new folder, or adds only missing files (`/XC /XN /XO`). `guilda health` shows how old the last good backup is. | `Guilda.Backup.psm1` |
| App updates | `guilda apps list/update/hold/release/setup` with the `Microsoft.WinGet.Client` module: what can be updated, update one or all, and a hold list of apps that must stay on their version. | `Guilda.Apps.psm1` |
| Weekly notice | `guilda schedule on` registers a task (Mondays 10:00, as the signed-in user, not elevated) that runs `guilda check --notify`: health and security warnings and the number of app updates, as a Windows notification. **It changes nothing.** | `Guilda.Apps.psm1` |
| Several PCs | `guilda report --out \\server\share` writes `<PC>.json` per PC; `guilda fleet \\server\share` makes one HTML page with a summary table and the details of each PC. | `Guilda.Fleet.psm1` |
| Network | `guilda net ping [host...]`: latency, jitter and loss to the router and public resolvers, or a game server; Wi-Fi or cable. `guilda net dns --provider cloudflare|quad9|google|reset|status`: DNS over HTTPS with Windows' own cmdlets, journalled, undone with `reset`. | `Guilda.Network.psm1` |
| Local AI | `guilda ai`: which Ollama models fit the graphics memory (or half the RAM without a card). `guilda ai use MODEL --default` writes `providers.ollama.model` and `assistant.provider` in the user's `core.toml`. | `Guilda.LocalAI.psm1`, `guilda-cli` |
| PC panel | A **PC** button in the shell opens a window with the health report, startup apps with on/off switches, and a game session button. It runs the same installed script. The button shows only when the tools are installed. | `PerformanceViewModel` (client library), `PerformanceWindow` (shell) |

### Change of plan: the weekly task notifies, it does not update

I had offered "update apps automatically". Many winget installers are machine-wide and show a UAC prompt.
A background task running as the user cannot answer one, and an elevated task updating software with
nobody watching is exactly the kind of silent change GuildaOS avoids. So the weekly task **only tells**
the user how many updates there are. Updating is `guilda apps update` (one app or `--all`), with
`-WhatIf` to see first.

### What the assistant may do

- T0 (read-only, output marked untrusted): `security_audit`, `backup_status`, `app_updates`,
  `network_test`, `local_ai_advice`.
- T1 (preview, then the user confirms): `backup_run`. It only adds files at the destination the user set.
- Not tools: changing DNS (needs an elevated prompt), updating apps (installers may prompt), restoring
  files and configuring backups. These stay commands the user runs.

The MCP server gets the same tools, because it takes them from `performance_tools()`.

### Encrypted DNS

- Only the documented cmdlets: `Add-/Set-/Remove-DnsClientDohServerAddress` and
  `Set-DnsClientServerAddress`. No `netsh`, no registry writes.
- `AutoUpgrade` is on and `AllowFallbackToUdp` is off: if the encrypted query fails, Windows does not
  quietly fall back to plain DNS.
- Refused on a PC joined to a company domain: the company's DNS finds its servers and must not be
  replaced.
- The journal keeps the **first** state seen (DHCP or static servers per adapter, earlier DoH entries).
  Changing provider twice and then `reset` goes back to what there was before GuildaOS. A reset checks
  every saved address and only touches DoH entries of the three known providers.

### The report for several PCs

The HTML is made to be opened from a shared folder that other people can write to. So every value is
HTML-encoded, CSS classes come from a fixed table, the page has a Content Security Policy that blocks
scripts (`default-src 'none'; style-src 'unsafe-inline'`), reports over 1 MB or in another format are
skipped and listed, and file names are cleaned.

### Local AI sizes

The rule is rough on purpose: about 0.6 GB per billion parameters at 4-bit, plus room for the context.
On a card with at least 4 GB the budget is VRAM − 1 GB; otherwise half the RAM − 1 GB on the CPU. Model
names are from Ollama's own documentation. With under about 3 GB to spare, `guilda ai` says a cloud
provider will work better.

## Consequences

- A small office gets a security check, backups and a one-page view of its PCs, all from the same
  `guilda` command and with no server.
- Nothing installs itself in the background, and the weekly task can be turned off with
  `guilda schedule off`.
- The notification, the VRAM value, SMB 1.0 detection and the scheduled task need the VM checks in
  [the verification log](../verification/2026-12-w12.md) before 1.0.0.

## Alternatives rejected

- **File History or the Windows Backup app:** File History cannot be configured by a documented
  command, and the Windows Backup app copies to OneDrive only. Robocopy works with any drive or share.
- **`/MIR` for backups:** a file deleted by mistake, or by ransomware, would then be deleted from the
  backup too.
- **A BurntToast-style module for notifications:** one more third-party dependency. Windows PowerShell
  5.1, which every Windows 11 has, can show a toast with a few lines.
- **Changing DNS through `netsh` or the registry:** the cmdlets exist and are documented.
- **A GuildaOS server for several PCs:** a shared folder and an HTML file need nothing to install or
  keep running.
