# VM de pruebas de Windows 11 (W0)

Todo lo que construye GuildaOS se prueba primero en una máquina virtual. Esta guía crea una VM
**reproducible** desde la ISO oficial y guarda una **instantánea limpia** (`guilda-clean`) a la que
puedes volver en cualquier momento.

## 1. Descarga la ISO oficial y apunta su hash

| Uso | ISO | Dónde |
|---|---|---|
| VM (recomendado) | Windows 11 Enterprise **Evaluation** (90 días) | Microsoft Evaluation Center |
| PC físico | Windows 11 (multiedición, incluye Pro) | microsoft.com → Descargar Windows 11 → «Descargar imagen de disco (ISO)» |

En la página de descarga, Microsoft publica el **SHA-256** de cada idioma. Cópialo: los scripts
se niegan a usar una ISO cuyo hash no coincida. Si quieres que quede registrado, añádelo a
`builder/manifests/iso-hashes.json`; el formato está explicado en el propio fichero.

> Nunca uses ISOs «aligeradas» descargadas de internet ni actives Windows con herramientas no
> oficiales. Ver [ADR-0002](../../decisions/0002-windows-edition-and-licensing.md).

## 2a. Hyper-V (Windows 11 Pro)

1. Activa Hyper-V (PowerShell como administrador) y reinicia:
   ```powershell
   Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-All
   ```
2. Instala PowerShell 7 si no lo tienes: `winget install Microsoft.PowerShell`.
3. Abre **PowerShell 7 como administrador** en la raíz del repositorio:
   ```powershell
   Import-Module .\tools\vm\hyperv\GuildaTestVM.psm1
   New-GuildaTestVM -Name guilda-w0 -IsoPath D:\iso\Win11_Eval.iso -ExpectedSha256 <sha256> -WhatIf   # revisar
   New-GuildaTestVM -Name guilda-w0 -IsoPath D:\iso\Win11_Eval.iso -ExpectedSha256 <sha256>
   ```
   Crea una VM de **generación 2** con **Arranque seguro** (plantilla `MicrosoftWindows`), **vTPM**,
   4 vCPU, 8 GB de RAM y un disco de 80 GB (`-ProcessorCount`, `-MemoryGB` y `-DiskSizeGB` para
   cambiarlo). La carpeta por defecto es `C:\GuildaVMs`.
4. Arranca la VM desde el Administrador de Hyper-V (o `Start-VM guilda-w0; vmconnect localhost guilda-w0`),
   pulsa una tecla en «Press any key to boot from CD or DVD» e instala Windows.
   La cuenta local con `autounattend.xml` llega en W1. En W0 la instalación es manual.
5. Cuando termines (sin instalar nada más), **apaga Windows desde dentro** y guarda la base:
   ```powershell
   Save-GuildaVMBaseline -Name guilda-w0
   ```
6. Para volver al estado limpio cuando quieras:
   ```powershell
   Restore-GuildaVMBaseline -Name guilda-w0
   ```
7. Para borrar la VM: `Remove-GuildaTestVM -Name guilda-w0` (pide confirmación).

Los comandos solo actúan sobre VMs creadas por GuildaOS: las identifican por una marca en el campo
*Notes*. Tus otras VMs no se tocan.

## 2b. QEMU/KVM (Linux)

1. Instala los paquetes:
   - Debian/Ubuntu: `sudo apt install qemu-system-x86 qemu-utils swtpm ovmf`
   - Fedora: `sudo dnf install qemu-kvm qemu-img swtpm edk2-ovmf`
   - Añade tu usuario al grupo `kvm` si `/dev/kvm` no es escribible.
2. Crea la VM:
   ```bash
   tools/vm/qemu/guilda-vm.sh create --name guilda-w0 --iso ~/iso/Win11_Eval.iso --sha256 <sha256> --dry-run  # revisar
   tools/vm/qemu/guilda-vm.sh create --name guilda-w0 --iso ~/iso/Win11_Eval.iso --sha256 <sha256>
   ```
3. Arranca e instala Windows (se abre una ventana; `--headless` usa VNC en `127.0.0.1:5901`):
   ```bash
   tools/vm/qemu/guilda-vm.sh start --name guilda-w0
   ```
4. Apaga Windows desde dentro y guarda la base (disco **+ variables UEFI + estado del TPM**):
   ```bash
   tools/vm/qemu/guilda-vm.sh baseline --name guilda-w0
   ```
5. Volver al estado limpio: `guilda-vm.sh restore --name guilda-w0`.
   Ver estado: `guilda-vm.sh status --name guilda-w0`. Borrar: `guilda-vm.sh remove --name guilda-w0 --yes`.

Las VMs viven en `~/.local/share/guildaos/vms/<nombre>/`.

### Arranque seguro y certificados de 2023

Los certificados de Microsoft de 2011 caducan en 2026, y los medios de instalación nuevos arrancan
con un gestor de arranque firmado por la **CA de 2023**. Si la VM QEMU da *Secure Boot violation*
al arrancar la ISO, la plantilla de variables OVMF de tu distribución todavía no incluye las claves
de 2023. **No desactives el Arranque seguro.** Opciones:

- Actualiza el paquete `ovmf` / `edk2-ovmf` de tu distribución.
- Pasa una plantilla de variables que sí las incluya con `--ovmf-vars`.

En Hyper-V, la plantilla `MicrosoftWindows` se actualiza con Windows Update del anfitrión.

VMware Workstation Pro no tiene scripts, pero hay una guía manual: [Probar la ISO en VMware](vm-vmware.md).

## Comprobación de aceptación de W0

- [ ] La VM arranca con Arranque seguro activo (en la VM: `Confirm-SecureBootUEFI` devuelve `True`).
- [ ] TPM 2.0 presente (`Get-Tpm` → `TpmPresent : True`).
- [ ] Windows instalado y actualizado con Windows Update.
- [ ] Base `guilda-clean` guardada.
- [ ] `Restore-GuildaVMBaseline` / `guilda-vm.sh restore` devuelve la VM al estado limpio.
- [ ] Métricas de referencia tomadas con `learning/metrics/Get-GuildaSystemMetrics.ps1 -Label w0-clean`.
