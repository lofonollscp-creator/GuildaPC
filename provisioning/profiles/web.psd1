# SPDX-License-Identifier: GPL-3.0-or-later
# GuildaOS profile "web" (W2, spec 7.4): browsers and mail, with privacy policies.
# Browser policies are machine policies (HKLM\SOFTWARE\Policies\...). Both browsers then show
# "Managed by your organization": that is how Chromium signals that a policy is set.
# Check them in brave://policy and chrome://policy (an unknown policy name shows an error there).
# Choice documented in ADR-0010: Brave + Chrome (owner's request) instead of ungoogled-chromium,
# because both update themselves and are in winget with hashes.
@{
    Description = 'GuildaOS web: Brave, Chrome, Firefox and Thunderbird, with telemetry and upsells off.'
    Version     = '1.0.0'
    Includes    = @()
    Settings    = @(
        # ---------------------------------------------------------------- browsers & mail ---
        @{ Id = 'web.brave'; Type = 'WinGetPackage'; PackageId = 'Brave.Brave'
            Description = 'Brave browser (Chromium with built-in tracker blocking).'; Explain = 'Navegador Brave: Chromium con bloqueo de rastreadores.'; Linux = 'Repositorio apt oficial de Brave.' }
        @{ Id = 'web.chrome'; Type = 'WinGetPackage'; PackageId = 'Google.Chrome'
            Description = 'Google Chrome (enterprise MSI, machine-wide, self-updating).'; Explain = 'Google Chrome para todos los usuarios; se actualiza solo.'; Linux = 'Repositorio apt oficial de Google.' }
        @{ Id = 'web.firefox'; Type = 'WinGetPackage'; PackageId = 'Mozilla.Firefox'
            Description = 'Mozilla Firefox.'; Explain = 'Firefox, el navegador no basado en Chromium.'; Linux = 'apt install firefox (o el .deb de Mozilla).' }
        @{ Id = 'web.thunderbird'; Type = 'WinGetPackage'; PackageId = 'Mozilla.Thunderbird'
            Description = 'Mozilla Thunderbird mail client.'; Explain = 'Cliente de correo Thunderbird.'; Linux = 'apt install thunderbird.' }
        @{ Id = 'web.tor-browser'; Type = 'WinGetPackage'; PackageId = 'TorProject.TorBrowser'; Scope = 'Any'; Optional = $true
            Description = 'Tor Browser (optional).'; Explain = 'Navegador Tor (opcional).'; Linux = 'torbrowser-launcher.' }
        @{ Id = 'web.yt-dlp'; Type = 'WinGetPackage'; PackageId = 'yt-dlp.yt-dlp'; Scope = 'Any'; Optional = $true
            Description = 'yt-dlp media downloader (optional).'; Explain = 'Descargador de vídeo/audio por línea de comandos (opcional).'; Linux = 'pipx install yt-dlp.' }

        # ---------------------------------------------------------------- Brave policies ----
        @{ Id = 'web.brave-rewards-off'; Type = 'Registry'; Hive = 'Machine'; Path = 'SOFTWARE\Policies\BraveSoftware\Brave'; Name = 'BraveRewardsDisabled'; Kind = 'DWord'; Value = 1
            Description = 'Brave: turn off Brave Rewards (BAT ads).'; Explain = 'Brave sin Rewards ni anuncios con BAT.'; Linux = 'Mismas políticas en /etc/brave/policies/managed/*.json.' }
        @{ Id = 'web.brave-wallet-off'; Type = 'Registry'; Hive = 'Machine'; Path = 'SOFTWARE\Policies\BraveSoftware\Brave'; Name = 'BraveWalletDisabled'; Kind = 'DWord'; Value = 1
            Description = 'Brave: turn off the crypto wallet and web3 features.'; Explain = 'Brave sin monedero de criptomonedas ni web3.'; Linux = '/etc/brave/policies/managed.' }
        @{ Id = 'web.brave-vpn-off'; Type = 'Registry'; Hive = 'Machine'; Path = 'SOFTWARE\Policies\BraveSoftware\Brave'; Name = 'BraveVPNDisabled'; Kind = 'DWord'; Value = 1
            Description = 'Brave: hide the paid Brave VPN.'; Explain = 'Oculta la VPN de pago de Brave.'; Linux = '/etc/brave/policies/managed.' }
        @{ Id = 'web.brave-leo-off'; Type = 'Registry'; Hive = 'Machine'; Path = 'SOFTWARE\Policies\BraveSoftware\Brave'; Name = 'BraveAIChatEnabled'; Kind = 'DWord'; Value = 0
            Description = 'Brave: turn off Leo AI chat (GuildaOS has its own AI layer).'; Explain = 'Desactiva Leo, la IA de Brave (GuildaOS tendrá su propia capa de IA).'; Linux = '/etc/brave/policies/managed.' }
        @{ Id = 'web.brave-p3a-off'; Type = 'Registry'; Hive = 'Machine'; Path = 'SOFTWARE\Policies\BraveSoftware\Brave'; Name = 'BraveP3AEnabled'; Kind = 'DWord'; Value = 0
            Description = 'Brave: no P3A product analytics.'; Explain = 'Sin analítica de producto (P3A).'; Linux = '/etc/brave/policies/managed.' }
        @{ Id = 'web.brave-stats-ping-off'; Type = 'Registry'; Hive = 'Machine'; Path = 'SOFTWARE\Policies\BraveSoftware\Brave'; Name = 'BraveStatsPingEnabled'; Kind = 'DWord'; Value = 0
            Description = 'Brave: no daily usage ping.'; Explain = 'Sin el "ping" diario de uso.'; Linux = '/etc/brave/policies/managed.' }
        @{ Id = 'web.brave-web-discovery-off'; Type = 'Registry'; Hive = 'Machine'; Path = 'SOFTWARE\Policies\BraveSoftware\Brave'; Name = 'BraveWebDiscoveryEnabled'; Kind = 'DWord'; Value = 0
            Description = 'Brave: no Web Discovery Project data.'; Explain = 'No contribuye datos de navegación al índice de Brave Search.'; Linux = '/etc/brave/policies/managed.' }
        @{ Id = 'web.brave-metrics-off'; Type = 'Registry'; Hive = 'Machine'; Path = 'SOFTWARE\Policies\BraveSoftware\Brave'; Name = 'MetricsReportingEnabled'; Kind = 'DWord'; Value = 0
            Description = 'Brave: no crash and usage reports.'; Explain = 'Sin informes de uso ni de fallos.'; Linux = '/etc/brave/policies/managed.' }

        # ---------------------------------------------------------------- Chrome policies ---
        @{ Id = 'web.chrome-metrics-off'; Type = 'Registry'; Hive = 'Machine'; Path = 'SOFTWARE\Policies\Google\Chrome'; Name = 'MetricsReportingEnabled'; Kind = 'DWord'; Value = 0
            Description = 'Chrome: no usage statistics and crash reports.'; Explain = 'Chrome no envía estadísticas de uso ni informes de fallos.'; Linux = '/etc/opt/chrome/policies/managed/*.json.' }
        @{ Id = 'web.chrome-feedback-off'; Type = 'Registry'; Hive = 'Machine'; Path = 'SOFTWARE\Policies\Google\Chrome'; Name = 'UserFeedbackAllowed'; Kind = 'DWord'; Value = 0
            Description = 'Chrome: no "send feedback" (it can attach page content and screenshots).'; Explain = 'Sin "Enviar comentarios", que puede adjuntar capturas de la página.'; Linux = '/etc/opt/chrome/policies/managed.' }

        # ---------------------------------------------------------------- Firefox policy ----
        @{ Id = 'web.firefox-telemetry-off'; Type = 'Registry'; Hive = 'Machine'; Path = 'SOFTWARE\Policies\Mozilla\Firefox'; Name = 'DisableTelemetry'; Kind = 'DWord'; Value = 1
            Description = 'Firefox: telemetry off (enterprise policy).'; Explain = 'Firefox sin telemetría (política empresarial).'; Linux = '/etc/firefox/policies/policies.json.' }
    )
}
