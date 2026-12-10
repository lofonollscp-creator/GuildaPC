# Nota de aprendizaje — W0: entorno, decisiones y VM de pruebas

## Qué hemos hecho

1. **Decisiones** (ADR 0001–0008): una capa sobre Windows oficial más un builder local; Pro en el PC
   y Enterprise Evaluation en las VMs; dos UIs intercambiables; licencia mixta; VMs en Hyper-V y en QEMU/KVM.
2. **Verificación de los ⚠️** con fuentes ([registro](../verification/2026-12-w0.md)). Lo más
   relevante: la versión vigente es 26H2, DSC v3 ya es GA, los certificados de Secure Boot de 2011
   caducan en 2026 y han desaparecido los atajos para crear una cuenta local en el OOBE.
3. **VMs reproducibles** con verificación del hash de la ISO, Secure Boot, TPM 2.0 y una base limpia restaurable.
4. **Métricas** de referencia (RAM, procesos, servicios, tareas, Appx, disco, arranque).

## Qué cambia en el sistema (y su equivalente en Linux)

En W0 **no se toca Windows**: solo se crean máquinas virtuales.

| Paso | Windows (Hyper-V) | Linux (QEMU/KVM) | Concepto |
|---|---|---|---|
| Firmware | `Set-VMFirmware -EnableSecureBoot On -SecureBootTemplate MicrosoftWindows` | OVMF `secboot` + VARS con claves MS, `-global cfi.pflash01.secure=on`, `smm=on` | La VM arranca solo cargadores firmados por las CA de su base de datos (DB) |
| TPM | `Set-VMKeyProtector` + `Enable-VMTPM` | `swtpm socket --tpm2` + `-device tpm-tis` | TPM 2.0 virtual: requisito de Windows 11, base de BitLocker y Measured Boot |
| Disco | VHDX dinámico | qcow2 (copy-on-write) | Disco que crece bajo demanda |
| Snapshot | `Checkpoint-VM` (incluye el estado del vTPM) | `qemu-img snapshot -c` **+ copia de VARS y del estado del TPM** | Un snapshot de disco no basta si el sistema depende de NVRAM o TPM (BitLocker se bloquearía) |

## Para pensar

- ¿Por qué no publicamos una ISO ya personalizada aunque sea gratis? Porque la licencia de
  Microsoft no permite redistribuir imágenes modificadas. Lo que publicamos es el *proceso*.
- ¿Por qué la verificación del hash es obligatoria? Es la primera defensa de la cadena de suministro:
  una ISO alterada compromete todo lo que construyas encima.
- En la edición Linux, `btrfs + snapper` hace snapshots del sistema *en caliente*. En Windows, el
  equivalente más cercano son los puntos de restauración y VSS (W5), con más limitaciones.

## Ejercicios

1. Crea la VM, instala Windows y, antes de guardar la base, ejecuta `Confirm-SecureBootUEFI` y `Get-Tpm`
   dentro de la VM. ¿Qué devuelven? ¿Qué pasaría con `New-GuildaTestVM` si desactivaras el Arranque seguro?
2. Toma métricas con `Get-GuildaSystemMetrics.ps1 -Label w0-clean -SettleSeconds 300` (como
   administrador). ¿Cuántos servicios automáticos y tareas programadas tiene un Windows 11 recién
   instalado? Compáralo con `systemctl list-unit-files --state=enabled | wc -l` y
   `systemctl list-timers --all` en la edición Linux.
3. En QEMU: guarda la base, borra a mano `~/.local/share/guildaos/vms/guilda-w0/baseline/tpm` y ejecuta
   `restore`. ¿Qué ocurre y por qué el script se niega? ¿Qué pasaría con BitLocker si solo restauraras el disco?
4. Busca en tu equipo físico (sin cambiar nada) si el firmware ya tiene el certificado «Windows UEFI CA 2023»:
   `[System.Text.Encoding]::ASCII.GetString((Get-SecureBootUEFI db).bytes) -match 'Windows UEFI CA 2023'`
   (PowerShell como administrador). Anota el resultado: lo necesitaremos en W3.
5. Abre `bcdedit /enum` (solo lectura) en la VM y compáralo con `/boot/grub/grub.cfg`. ¿Por qué el
   BCD está en la lista «nunca» de la IA?
