# Installing and updating GuildaOS (W10)

From 1.0.0-rc.1, GuildaOS ships as a **release bundle**: one zip per version on the project's GitHub
Releases page, plus a `SHA256SUMS` file and an SBOM. You no longer need a clone of the repository or any
developer tools.

> Install it in the test VM first ([guide](test-vm.md)). The release candidate is **not code-signed yet**:
> Windows SmartScreen may warn about it. Check the download as shown below before you run anything.

## 1. What you need

- Windows 11, with an administrator account.
- PowerShell 7.4 or later (`winget install Microsoft.PowerShell`).
- Python, installed **for all users**, of the version the release was built for. The file
  `wheelhouse\python-version.txt` in the bundle names it (3.14 for 1.0.0-rc.1). The `dev` profile installs
  it. If you don't have it, `-InstallPython` installs it with winget.

## 2. Download and check

From the release page, download `GuildaOS-<version>-win-x64.zip` and `SHA256SUMS`. Then, in PowerShell:

```powershell
(Get-FileHash .\GuildaOS-1.0.0-rc.1-win-x64.zip -Algorithm SHA256).Hash.ToLower()
Get-Content .\SHA256SUMS
```

The two values must be the same. With the [GitHub CLI](https://cli.github.com/) you can also check **where
it was built**, which shows that GitHub's own runners built it from this repository:

```powershell
gh attestation verify .\GuildaOS-1.0.0-rc.1-win-x64.zip --repo lofonollscp-creator/GuildaPC
```

Then unpack the zip.

## 3. Install

Open **PowerShell 7 as administrator** in the unpacked folder:

```powershell
.\Install-GuildaOS.ps1 -WhatIf          # shows what it would do, changes nothing
.\Install-GuildaOS.ps1                  # the default components
.\Install-GuildaOS.ps1 -Component Chat, ClaudeCode    # add optional parts
```

The installer checks every file against `manifest.json` first and stops if anything differs. A signed
release must also be signed, in every file, by one publisher.

| Component | Installed by default | What you get |
|---|---|---|
| `Layer` | yes | Profiles, the ISO builder and the package checker, in `%ProgramFiles%\GuildaOS` |
| `Runtime` | yes | `guilda`, `guilda-mcp` and the core, in their own Python environment; `%ProgramFiles%\GuildaOS\bin` on the PATH |
| `PrivSvc` | yes | GuildaPrivSvc, for system changes you approve ([guide](system-changes.md)) |
| `Shell` | yes | The tray icon, Ctrl+Alt+Space and the chat window ([guide](chat-window.md)) |
| `Terminal` | yes | The GuildaAI module: Ctrl+G in PowerShell ([guide](terminal.md)) |
| `Chat` | no | The Tauri chat window |
| `ClaudeCode` | no | GuildaOS tools and skills for Claude Code ([guide](claude-code.md)) |

Other options:

- `-Member alice, bob` chooses who may use GuildaPrivSvc. By default, it is you.
- `-PythonPath C:\...\python.exe` uses a specific Python.
- `-InstallPython` installs the needed Python with winget.

Open a new terminal afterwards. If you were added to the `GuildaUsers` group, sign out and back in.

The File Explorer menu ("Ask Guilda") is **not** in the bundle until releases are signed ([why](explorer-menu.md)).

## 4. Update

```powershell
guilda update --check     # shows the installed and the newest version, and the changelog
guilda update             # downloads, checks, asks, then installs through a UAC prompt
```

What `guilda update` does:

1. It reads the project's releases on GitHub.
2. It downloads the zip and checks it against `SHA256SUMS`. If the GitHub CLI is installed, it also checks
   the build attestation.
3. It starts the updater through **UAC**. The updater copies the zip into a folder only administrators can
   write, checks its hash again, and only then installs it, with the same components you have now.

The installer refuses three things:

- an **older** version, unless you run it yourself with `-AllowDowngrade`;
- an **unsigned** version once a signed one is installed;
- a version **signed by someone else**.

Settings, in `core.toml`:

```toml
[update]
repo = "lofonollscp-creator/GuildaPC"   # where releases come from
prerelease = false                      # also offer alpha/beta/rc versions
require_attestation = false             # refuse updates the GitHub CLI cannot verify
```

While you run a pre-release, such as 1.0.0-rc.1, newer pre-releases are offered anyway.

You can also update by hand. Download the new zip, check it as in step 2, and run its
`Install-GuildaOS.ps1`.

## 5. Uninstall

From the unpacked bundle folder, in PowerShell 7 as administrator:

```powershell
.\Install-GuildaOS.ps1 -Uninstall
```

Any version's bundle works. It removes the programs, the service, the shortcuts and the PATH entry.
It **keeps your data**:

- the assistant's settings and history;
- the journal and audit log;
- the overlay (`%ProgramData%\GuildaOS\overlay`);
- your local package repository.

## 6. Where things go

| Path | What |
|---|---|
| `%ProgramFiles%\GuildaOS` | Programs, the layer, `install.json` (version, components, publisher) |
| `%ProgramFiles%\GuildaOS\runtime` | The Python environment of the assistant |
| `%ProgramData%\GuildaOS\updates` | Updates being installed (administrators only) |
| `%LOCALAPPDATA%\GuildaOS\updates` | Downloads by `guilda update` |
