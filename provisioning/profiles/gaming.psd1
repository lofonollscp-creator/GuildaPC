# SPDX-License-Identifier: GPL-3.0-or-later
# GuildaOS profile "gaming" (W11, ADR-0022): lite + maintenance + Steam, with the other stores and the Intel
# driver app optional. Windows' own gaming options (Game Mode, hardware-accelerated GPU scheduling,
# optimizations for windowed games, per-game GPU) are not set here: Microsoft documents them only as
# switches in Settings, not as registry values, so 'guilda gaming' checks the PC and opens the right page.
# 'guilda gamemode on' and 'guilda bench' do the rest.
@{
    Description = 'GuildaOS gaming: lite + maintenance + Steam; Epic, GOG, Discord and the Intel driver app optional.'
    Version     = '1.0.0'
    Includes    = @('base', 'essentials', 'maintenance')
    Settings    = @(
        @{ Id = 'gaming.steam'; Type = 'WinGetPackage'; PackageId = 'Valve.Steam'
            Description = 'Steam (Valve).'; Explain = 'La tienda y lanzador de juegos de Valve.'; Linux = 'Steam para Linux con Proton.' }
        @{ Id = 'gaming.epic'; Type = 'WinGetPackage'; PackageId = 'EpicGames.EpicGamesLauncher'; Optional = $true
            Description = 'Epic Games Launcher (optional).'; Explain = 'Tienda de Epic Games (opcional).'; Linux = 'Heroic Games Launcher.' }
        @{ Id = 'gaming.gog'; Type = 'WinGetPackage'; PackageId = 'GOG.Galaxy'; Optional = $true
            Description = 'GOG Galaxy (optional).'; Explain = 'Tienda de GOG, juegos sin DRM (opcional).'; Linux = 'Heroic Games Launcher o Lutris.' }
        @{ Id = 'gaming.discord'; Type = 'WinGetPackage'; PackageId = 'Discord.Discord'; Scope = 'Any'; Optional = $true
            Description = 'Discord (optional).'; Explain = 'Chat de voz y texto para jugar en grupo (opcional).'; Linux = 'Flatpak de Discord.' }
        @{ Id = 'gaming.intel-dsa'; Type = 'WinGetPackage'; PackageId = 'Intel.IntelDriverAndSupportAssistant'; Optional = $true
            Description = 'Intel Driver & Support Assistant, for Intel graphics drivers (optional; guilda gaming says if it applies).'; Explain = 'Mantiene al día los controladores de Intel, también los de la gráfica integrada (opcional).'; Linux = 'Los controladores de Intel vienen en el kernel y Mesa.' }
    )
}
