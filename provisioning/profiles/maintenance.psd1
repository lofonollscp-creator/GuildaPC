# SPDX-License-Identifier: GPL-3.0-or-later
# GuildaOS profile "maintenance" (W11, ADR-0022): keeps the PC tidy without anyone having to remember.
# Included by lite, standard, full, business and gaming. Policies checked on learn.microsoft.com
# (Policy CSP - Storage, 2026-12-13). Delivery Optimization is not set: Windows 11 already limits peers to
# the local network by default (Delivery Optimization reference), so there is nothing to change.
@{
    Description = 'GuildaOS maintenance: Storage Sense on, with temporary files cleanup.'
    Version     = '1.0.0'
    Includes    = @()
    Settings    = @(
        @{ Id = 'maintenance.storage-sense'; Type = 'Registry'; Hive = 'Machine'; Path = 'SOFTWARE\Policies\Microsoft\Windows\StorageSense'; Name = 'AllowStorageSenseGlobal'; Kind = 'DWord'; Value = 1; Editions = @('Pro', 'Enterprise', 'Education')
            Description = 'Storage Sense on (policy "Allow Storage Sense"; default cadence: when free disk space is low).'
            Explain = 'El Sensor de almacenamiento libera espacio solo cuando el disco se llena: vacía la papelera antigua y los temporales. Puedes cambiar cada cuánto en Configuración > Almacenamiento.'
            Linux = 'systemd-tmpfiles y un timer de limpieza (o BleachBit).' }
        @{ Id = 'maintenance.storage-sense-temp'; Type = 'Registry'; Hive = 'Machine'; Path = 'SOFTWARE\Policies\Microsoft\Windows\StorageSense'; Name = 'AllowStorageSenseTemporaryFilesCleanup'; Kind = 'DWord'; Value = 1; Editions = @('Pro', 'Enterprise', 'Education')
            Description = 'Storage Sense may delete temporary files that apps no longer use.'
            Explain = 'Borra los archivos temporales que las aplicaciones ya no usan.'
            Linux = 'systemd-tmpfiles-clean.timer.' }
    )
}
