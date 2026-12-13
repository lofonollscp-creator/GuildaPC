# SPDX-License-Identifier: GPL-3.0-or-later
# GuildaOS profile "business" (W11, ADR-0022): a work PC ready in minutes. standard (browsers, Microsoft 365,
# PDF) plus Teams and maintenance, and new Windows versions wait 30 days (Windows Update for Business).
# Security updates are not delayed. Restarts are already handled by base (active hours 8-23, no automatic
# restart while someone is signed in).
# Registry values checked on learn.microsoft.com (Configure Windows Update for Business, 2026-12-13). Windows Update for Business needs Pro, Enterprise or Education.
@{
    Description = 'GuildaOS business: standard + Teams, maintenance, feature updates 30 days later (Windows Update for Business).'
    Version     = '1.0.0'
    Includes    = @('base', 'essentials', 'web', 'office', 'maintenance')
    Settings    = @(
        @{ Id = 'business.teams'; Type = 'WinGetPackage'; PackageId = 'Microsoft.Teams'; Scope = 'Any'
            Description = 'Microsoft Teams (work or school).'; Explain = 'Teams para trabajo: chat, reuniones y archivos del equipo.'; Linux = 'Teams en el navegador (no hay cliente oficial).' }
        @{ Id = 'business.bitwarden'; Type = 'WinGetPackage'; PackageId = 'Bitwarden.Bitwarden'; Scope = 'Any'; Optional = $true
            Description = 'Bitwarden password manager, for teams that share passwords (optional).'; Explain = 'Gestor de contraseñas con cuenta y bóvedas compartidas para el equipo (opcional; KeePassXC ya está para uso local).'; Linux = 'Flatpak o AppImage de Bitwarden.' }
        @{ Id = 'business.wireguard'; Type = 'WinGetPackage'; PackageId = 'WireGuard.WireGuard'; Optional = $true
            Description = 'WireGuard VPN client (optional).'; Explain = 'Cliente VPN WireGuard, si la empresa usa esa VPN (opcional).'; Linux = 'apt install wireguard.' }
        @{ Id = 'business.openvpn'; Type = 'WinGetPackage'; PackageId = 'OpenVPNTechnologies.OpenVPN'; Optional = $true
            Description = 'OpenVPN client (optional).'; Explain = 'Cliente OpenVPN, si la empresa usa esa VPN (opcional).'; Linux = 'apt install openvpn network-manager-openvpn.' }
        @{ Id = 'business.wu-defer-feature'; Type = 'Registry'; Hive = 'Machine'; Path = 'SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'; Name = 'DeferFeatureUpdates'; Kind = 'DWord'; Value = 1; Editions = @('Pro', 'Enterprise', 'Education')
            Description = 'Windows Update for Business: defer feature updates (new Windows versions).'; Explain = 'Las versiones nuevas de Windows llegan más tarde, cuando ya se han corregido sus primeros fallos. Las actualizaciones de seguridad no se retrasan.'; Linux = 'Quedarse en una versión LTS y actualizar de versión cuando salga la .1.' }
        @{ Id = 'business.wu-defer-feature-days'; Type = 'Registry'; Hive = 'Machine'; Path = 'SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'; Name = 'DeferFeatureUpdatesPeriodInDays'; Kind = 'DWord'; Value = 30; Editions = @('Pro', 'Enterprise', 'Education')
            Description = 'Feature updates wait 30 days after their release.'; Explain = '30 días de margen para cada versión nueva de Windows.'; Linux = 'Esperar a la primera revisión de una versión nueva.' }
    )
}
