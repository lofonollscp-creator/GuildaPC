# SPDX-License-Identifier: GPL-3.0-or-later
# GuildaOS profile "essentials" (W2, spec 7.1): everyday tools for every GuildaOS machine.
# Software comes from the winget community repository only (ADR-0010): every manifest carries the
# installer's SHA-256, which winget checks before running it. Ids were checked on 2026-12-10 and
# are re-checked in the VM with tools/software/Test-GuildaWinGetIds.ps1 (docs/verification/2026-12-w2.md).
#
# WinGetPackage fields: PackageId (exact), Source (winget|msstore, default winget),
# Scope (Machine|User|Any, default Machine), optional Version (pin) and Custom (installer args).
# Optional = $true: only installed with -IncludeOptional <Id> (or '*').
@{
    Description = 'GuildaOS essentials: PowerShell 7, PowerToys, Git, 7-Zip, Sysinternals, KeePassXC, VLC, Claude Desktop, Windows Sandbox.'
    Version     = '1.0.0'
    Includes    = @()
    Settings    = @(
        @{ Id = 'essentials.powershell'; Type = 'WinGetPackage'; PackageId = 'Microsoft.PowerShell'
            Description = 'PowerShell 7 (GuildaOS tooling needs 7.4+).'; Explain = 'PowerShell 7, la shell moderna (Windows trae la 5.1).'; Linux = 'bash/zsh; PowerShell también existe para Linux.' }
        @{ Id = 'essentials.powertoys'; Type = 'WinGetPackage'; PackageId = 'Microsoft.PowerToys'
            Description = 'PowerToys (FancyZones, PowerToys Run, Keyboard Manager).'; Explain = 'Utilidades de Microsoft: zonas de ventanas, lanzador, remapeo de teclas.'; Linux = 'KWin (mosaico), KRunner, input-remapper.' }
        @{ Id = 'essentials.git'; Type = 'WinGetPackage'; PackageId = 'Git.Git'
            Description = 'Git for Windows (includes Git Bash, used by Claude Code).'; Explain = 'Git con Git Bash; Claude Code lo usa como shell.'; Linux = 'apt install git.' }
        @{ Id = 'essentials.7zip'; Type = 'WinGetPackage'; PackageId = '7zip.7zip'
            Description = '7-Zip archiver.'; Explain = 'Compresor 7-Zip (7z, zip, tar, iso...).'; Linux = 'apt install 7zip; Ark en KDE.' }
        @{ Id = 'essentials.sysinternals'; Type = 'WinGetPackage'; PackageId = 'Microsoft.Sysinternals.Suite'
            Description = 'Sysinternals Suite (Process Explorer, Autoruns, Procmon...).'; Explain = 'Herramientas de diagnóstico de Microsoft: procesos, arranque, registro en vivo.'; Linux = 'htop, systemctl list-unit-files, strace.' }
        @{ Id = 'essentials.windirstat'; Type = 'WinGetPackage'; PackageId = 'WinDirStat.WinDirStat'
            Description = 'WinDirStat disk usage viewer.'; Explain = 'Muestra qué ocupa el disco.'; Linux = 'Filelight, ncdu.' }
        @{ Id = 'essentials.everything'; Type = 'WinGetPackage'; PackageId = 'voidtools.Everything'
            Description = 'Everything instant file name search.'; Explain = 'Búsqueda instantánea de archivos por nombre.'; Linux = 'locate/plocate, Baloo.' }
        @{ Id = 'essentials.keepassxc'; Type = 'WinGetPackage'; PackageId = 'KeePassXCTeam.KeePassXC'
            Description = 'KeePassXC password manager (local, offline database).'; Explain = 'Gestor de contraseñas local, sin nube.'; Linux = 'apt install keepassxc.' }
        @{ Id = 'essentials.vlc'; Type = 'WinGetPackage'; PackageId = 'VideoLAN.VLC'
            Description = 'VLC media player.'; Explain = 'Reproductor multimedia VLC.'; Linux = 'apt install vlc.' }
        @{ Id = 'essentials.claude-desktop'; Type = 'WinGetPackage'; PackageId = 'Anthropic.Claude'; Scope = 'Any'
            Description = 'Claude Desktop app (MSIX; installed for the user running the provisioning).'; Explain = 'App de escritorio de Claude. Inicias sesión con tu cuenta; GuildaOS no guarda ninguna clave.'; Linux = 'Sin cliente oficial; se usa la web.' }
        @{ Id = 'essentials.windows-sandbox'; Type = 'OptionalFeature'; FeatureName = 'Containers-DisposableClientVM'; State = 'Enabled'; Editions = @('Pro', 'Enterprise', 'Education')
            Description = 'Windows Sandbox (disposable VM to try untrusted programs).'; Explain = 'Escritorio desechable para probar programas dudosos; se borra al cerrarlo.'; Linux = 'firejail, bubblewrap o una VM con snapshot.' }
    )
}
