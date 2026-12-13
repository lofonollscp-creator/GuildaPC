# SPDX-License-Identifier: GPL-3.0-or-later
# GuildaOS profile "standard" (2026-12-11): lite plus browsers and office, without the development tools.
@{
    Description = 'GuildaOS standard: base + essentials + web + office + maintenance.'
    Version     = '1.0.0'
    Includes    = @('base', 'essentials', 'web', 'office', 'maintenance')
    Settings    = @()
}
