# PC tools: security, backups, apps, several PCs, network and local AI

New in W12 ([ADR-0023](../../decisions/0023-pc-tools.md)). They join the
[performance tools](performance.md) and work the same way: from the `guilda` command, from the assistant,
or with `provisioning/performance/Invoke-GuildaPerformance.ps1`. Add `--json` to read the result from
another program.

> Try everything in the test VM first ([test-vm.md](test-vm.md)).

## Security audit

```powershell
guilda security
```

It checks the antivirus and how old its signatures are, tamper protection, the firewall, BitLocker,
Secure Boot, the TPM, memory integrity, UAC, SmartScreen, how many administrators there are and whether
you work as one, Remote Desktop, SMB 1.0, the guest account and the last update.

**It changes nothing.** Each warning says how *you* turn the missing protection on (for example
`start windowsdefender:`). Some items (BitLocker, Secure Boot, TPM) can only be read from an elevated
terminal; otherwise it says so instead of guessing.

## Backups

```powershell
guilda backup set E:\                          # once: an external drive or a network folder
guilda backup set \\nas\backups --folder MyDocuments --folder D:\Clients
guilda backup run                              # copy now
guilda backup                                  # where, which folders, how old the last good one is
guilda backup restore Documents                # to %USERPROFILE%\GuildaRestore\<date>\Documents
guilda backup restore Documents --to C:\Users\ana\Documents   # only adds what is missing
```

- By default it copies Documents, Desktop, Pictures, Videos and Music.
- Copies go to `<destination>\GuildaBackup\<PC>\<user>\<folder>`.
- **Nothing is ever deleted at the destination.** If you delete a file by mistake (or ransomware encrypts
  it), the earlier copy is still there.
- After copying it checks the copy. Each folder ends as `Verified`, `Unverified` (files were in use),
  `Failed` or `Missing`. The log is in `%LOCALAPPDATA%\GuildaOS\performance\backup-logs`.
- A restore **never overwrites** a file that exists.
- `guilda health` warns when the last good backup is more than 7 days old.

You can ask the assistant "back up now": it shows what it will do and waits for you to confirm.

## App updates

```powershell
guilda apps setup                    # once: installs the Microsoft.WinGet.Client module for your user
guilda apps                          # which apps have a new version
guilda apps update Mozilla.Firefox   # one
guilda apps update --all             # all except held ones
guilda apps hold VideoLAN.VLC        # keep this one on its version
guilda apps release VideoLAN.VLC
```

Some installers ask for administrator permission (UAC), so you start updates yourself.

## Weekly notice

```powershell
guilda schedule on      # Mondays at 10:00, as you, not elevated
guilda schedule         # status and the last result
guilda schedule off
guilda check --notify   # the same, now
```

When there are health or security warnings, or app updates, a Windows notification appears. **It installs
and changes nothing.** That was the first idea, but a background task cannot answer a UAC prompt, and
updating with nobody watching is exactly what GuildaOS avoids.

## Report for several PCs

On each PC (with the weekly task, or by hand):

```powershell
guilda report --out \\server\reports
```

On yours:

```powershell
guilda fleet \\server\reports      # writes \\server\reports\fleet.html
```

The page has a table with antivirus, BitLocker, firewall, updates, backup and app updates for each PC,
and the details below. It has no scripts and all text is escaped, so it is safe even if other people can
write to the folder. Files that are not GuildaOS reports are skipped and listed.

## Network

```powershell
guilda net ping                         # router, 1.1.1.1 and 9.9.9.9
guilda net ping eu.game-server.example --count 50
guilda net dns --provider quad9         # encrypted DNS (DoH); elevated terminal
guilda net dns                          # status
guilda net dns --provider reset         # back to how it was
```

- `ping` gives average latency, **jitter** (how much it varies) and loss, and whether you are on Wi-Fi or
  cable. For games, more than 30 ms of jitter or more than 1 % loss is noticeable.
- `dns` uses Windows' own cmdlets and turns on "encrypted only": if an encrypted query fails, Windows does
  not quietly fall back to plain DNS. It saves how the network was the first time, and `reset` puts it all
  back.
- It refuses on a PC joined to a company domain: the company decides the DNS.

## Local AI sized to your graphics card

```powershell
guilda ai                               # which Ollama models fit your GPU (or RAM)
ollama pull llama3.1:8b
guilda ai use llama3.1:8b --default     # the assistant uses it, with no API key
```

With a card of 4 GB or more the model runs on the GPU; otherwise on the CPU with half the RAM, more
slowly. With very little memory it says a cloud provider will work better. `guilda ai use` writes
`providers.ollama.model` (and with `--default`, `assistant.provider`) in your `core.toml`.

## The PC panel in the chat window

The **PC** button in the GuildaOS window opens a panel with the health report, startup apps with
switches, and the game session button. It uses the same tools; what you turn off is undone with
`guilda startup undo`. Windows Security entries cannot be turned off.
