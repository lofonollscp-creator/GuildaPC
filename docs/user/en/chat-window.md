# The chat window and the tray icon (W6)

GuildaOS keeps a small icon in the notification area (the tray). Press **Ctrl+Alt+Space** in any app to open the chat window, and **Esc** to hide it again.

## What you can do

- **Chat** with the assistant. **Enter** sends the message and **Shift+Enter** starts a new line. **Stop** cancels an answer that is still running.
- **Change provider** with the box at the top left. The change applies to new chats.
- **New → New private chat** starts a chat that is never saved.
- **History** lists your saved chats. Each one can be reopened or deleted, and you can also delete all of them.
- **Undo** reverts the last change to your files, or the last system change.
- **Approve or Reject.** When the assistant wants to make a change, it shows exactly what it will do, with two buttons. Nothing happens until you answer. If you don't answer within 5 minutes, the change is rejected.
  - System changes (services, policies, programs) also show **a second Windows dialog** from GuildaPrivSvc. Check it too: it is the one that counts.
  - If the window is hidden, a **notification** tells you that an approval is waiting. Click it to open the window.

Tray icon menu: Open chat, New chat, Undo the last file change, Undo the last system change, Start at sign-in, Quit GuildaOS.

## Where things are kept

- **Saved chats**: `%LOCALAPPDATA%\GuildaOS\history`, one file per chat. They are **encrypted with your Windows account** (DPAPI), so another user, or a copy of the disk, cannot read them. To stop saving chats altogether, add this to `%APPDATA%\GuildaOS\core.toml`:

  ```toml
  [history]
  enabled = false
  ```

- **The assistant's log**: `%LOCALAPPDATA%\GuildaOS\logs\guilda-core.log`.

## Changing the shortcut

```toml
[ui]
hotkey = "Ctrl+Shift+G"
```

The shortcut must include Ctrl or Alt. The Windows key and F12 cannot be used, because Windows keeps them for itself. If another app already uses the shortcut, the chat window says so, and you can still open the chat from the tray icon.

## Starting at sign-in

The window starts with Windows: an entry in your own user's Run key, which needs no administrator rights. To stop that, untick **Start at sign-in** in the tray menu; GuildaOS remembers the choice.

## Install (for now, from the repository)

The installer comes in W10. Until then:

1. Install the assistant into a Python environment, as in [the assistant guide](assistant.md).
2. Tell the window which Python to use. Point it at the `pythonw.exe` of that environment:

   ```powershell
   [Environment]::SetEnvironmentVariable('GUILDA_CORE_PYTHON', "$PWD\.venv\Scripts\pythonw.exe", 'User')
   ```

3. Build and start the window (it needs the .NET 10 SDK):

   ```powershell
   dotnet build src/guilda-ui/winui/src/Guilda.Ui.Shell -c Release -p:Platform=x64
   & src/guilda-ui/winui/src/Guilda.Ui.Shell/bin/x64/Release/net10.0-windows10.0.26100.0/win-x64/GuildaShell.exe
   ```

The window starts the assistant in the background (`guilda-core`), and restarts it if it stops. If it stops more than 5 times in 5 minutes, the window stops trying and says so. The `guilda` command keeps working on its own, with or without the window.

## Good to know

- The window never runs as administrator, and the assistant cannot make system changes without both of your approvals.
- Only your own user can talk to the assistant. Other users on the same PC, and the network, cannot connect to it.
