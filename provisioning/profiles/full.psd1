# SPDX-License-Identifier: GPL-3.0-or-later
# GuildaOS profile "full" (W2): base settings plus every software profile.
@{
    Description = 'GuildaOS full: base + web + office + dev (which includes essentials) + maintenance.'
    Version     = '1.0.0'
    Includes    = @('base', 'web', 'office', 'dev', 'maintenance')
    Settings    = @()
}
