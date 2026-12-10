# The assistant in the terminal: Ctrl+G (W6)

The **GuildaAI** PowerShell module adds the assistant to the command line:

- Type what you want in plain words and press **Ctrl+G**. The line is replaced by **a PowerShell command**. **It is not run**: read it, change it if you like, and press Enter only if it is what you want.
- On an **empty line**, **Ctrl+G** explains the last error and how to fix it.

If there is no safe command for the request, the answer is a line that starts with `#`, explaining why. Your line is left as it was.

## Install

The release bundle installs the module for all users (`Terminal` component, [guide](install-and-update.md)); then add `Enable-GuildaKeyHandler` to your `$PROFILE`.

### From the repository (developers)

You need PowerShell 7.4 or later and the `guilda` command (see [the assistant guide](assistant.md)).

```powershell
Import-Module ./src/guilda-pwsh/GuildaAI/GuildaAI.psd1
Enable-GuildaKeyHandler
```

To have it in every session, add both lines to your `$PROFILE`. Alternatively, copy the `GuildaAI` folder to `~\Documents\PowerShell\Modules`, and then `Import-Module GuildaAI` is enough.

## A Windows Terminal profile

```powershell
Install-GuildaTerminalProfile -IconPath provisioning/branding/generated/guilda.ico
```

This adds a **GuildaOS** profile to Windows Terminal, which opens PowerShell with Ctrl+G ready. It is a "fragment" (a file in `%LOCALAPPDATA%\Microsoft\Windows Terminal\Fragments\GuildaOS`); your Terminal settings are not edited. Restart Terminal to see it. `Uninstall-GuildaTerminalProfile` removes it.

## Without the key

```powershell
Get-GuildaCommandSuggestion 'find files larger than 1 GB in my Downloads folder'
Get-GuildaErrorExplanation
guilda suggest "list the services that are stopped"
```

## Good to know

- The assistant only **suggests** the command: in this mode it has no tools and cannot run anything.
- What you type, your current folder and, for explanations, the last error message are sent to the configured provider. Do not use it on lines that contain passwords.
