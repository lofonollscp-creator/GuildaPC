# Ask Guilda in File Explorer (W6b)

Right-click one or more files or folders in File Explorer and choose **Ask Guilda**. The chat window opens with the files attached, ready for your question. Folders are not attached: their path is put in the text box instead (see [the chat window](chat-window.md#attaching-files)).

The entry is in Windows 11's main menu, not only under "Show more options". Up to 64 selected items are passed; items that are not files on disk (for example, a phone shown in Explorer) are skipped.

Nothing is sent until you press **Send**.

## Status: test VM only

Windows only shows menus like this one from a **signed package**. GuildaOS releases will be signed once the project's Azure Artifact Signing account is ready ([ADR-0019](../../decisions/0019-release.md)). Until then the menu can be installed **only in a test VM**, with a test certificate that the script creates on that VM. The script refuses to run on a physical PC.

### Install in the VM

You need, inside the VM:

- the GuildaOS shell built (see [the chat window](chat-window.md#install-for-now-from-the-repository));
- the Explorer DLL built: `cargo build --release` in `src/guilda-ui/explorer` (Rust);
- the Windows SDK (it brings MakeAppx and SignTool).

1. Put `guilda_explorer.dll` (from `src/guilda-ui/explorer/target/release/`) and `guilda.ico` (from `provisioning/branding/generated/`) next to `GuildaShell.exe`.
2. In an **elevated** PowerShell 7, see what will happen, then do it:

   ```powershell
   .\provisioning\explorer\Install-GuildaExplorerMenu.ps1 -InstallPath 'C:\path\to\the\GuildaShell\folder' -WhatIf
   .\provisioning\explorer\Install-GuildaExplorerMenu.ps1 -InstallPath 'C:\path\to\the\GuildaShell\folder'
   ```

3. Right-click a file in Explorer. If the entry does not appear, restart Explorer (Task Manager → Windows Explorer → Restart).

The script creates the certificate "GuildaOS Test Signing (VM only)" with a private key that cannot be exported, trusts it on that VM, signs the package and registers it. The certificate and the package never leave the VM.

### Remove it

```powershell
.\provisioning\explorer\Install-GuildaExplorerMenu.ps1 -Uninstall
```

This removes the menu and both copies of the test certificate. It removes only the certificates the script made.

## Good to know

- The menu code runs in a separate Windows process (`dllhost.exe`), not inside Explorer, so a problem in it cannot crash Explorer.
- It only reads which items you selected and starts `GuildaShell.exe`. If the shell is already running, it hands the files to it.
