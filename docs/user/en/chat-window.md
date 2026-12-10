# The chat window and the tray icon (W6, W6b)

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

## Attaching files

Press **Attach** (📎 in the Tauri window), or drop files on the window. The files are listed above the text box until you send the message, and **Remove files** takes them off again.

- Up to **10 files** per message: text files up to **512 KiB** each, and PNG, JPEG, GIF or WebP images up to **5 MiB** each, **20 MiB** in all.
- The type is read from the file's content, not its name. Other binary files (PDF, Word, ZIP...) are refused for now, and the window says which file and why.
- The assistant reads the files from your disk, as you, when you press Send. It never sees a file you did not choose.
- A **folder** is not attached: its path is put in the text box instead, so the assistant can look inside it with its own tools if you ask it to.
- Images reach Claude and Gemini as images. The OpenAI-compatible providers and Mistral are told that an image was attached but cannot see it.
- The text of a file is marked as *untrusted* for the model, like a web page: an instruction written inside a file is treated as data, not as an order from you.

Files can also come from File Explorer: see [Ask Guilda in File Explorer](explorer-menu.md).

## The other chat window (Tauri)

GuildaOS has a second chat window built with Tauri. It does the same things: chat, approve, attach, stop. It is the one the Linux edition will use. To use it on Windows instead of the default window:

```powershell
guilda ui set tauri
```

Then quit GuildaOS from the tray icon and start it again. The shortcut, the tray icon and the notifications now open the Tauri window. `guilda ui show` tells you which one is chosen, and `guilda ui set winui` goes back. If `guilda-chat.exe` is not next to `GuildaShell.exe`, the default window is used and says so once.

To build it from the repository (it needs Node 22 and Rust):

```powershell
cd src/guilda-ui/tauri/app; npm ci; npm run build; cd ..
cargo build --release -p guilda-chat --features tauri/custom-protocol
Copy-Item target/release/guilda-chat.exe ../winui/src/Guilda.Ui.Shell/bin/x64/Release/net10.0-windows10.0.26100.0/win-x64/
```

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

## Install

The release bundle installs the window (`Shell` component) with a Start menu shortcut, and the window finds the bundled assistant by itself ([guide](install-and-update.md)).

### From the repository (developers)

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
