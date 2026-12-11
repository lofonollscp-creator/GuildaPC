# Probar la ISO de GuildaOS en VMware Workstation Pro

Las VM de referencia de GuildaOS son Hyper-V y QEMU/KVM, que tienen scripts
([VM de pruebas](vm-de-pruebas.md), ADR-0006). Esta guía es para quien prefiera **VMware Workstation
Pro**. En VMware todo se hace a mano, desde su interfaz, y las comprobaciones son las mismas.

Sirve para cualquier ISO del builder. Está pensada para la ISO final para VM
([Construir la ISO final](iso-final.md), `-Target VM`), que **borra el disco 0 sin preguntar**. En una
VM, ese disco es el disco virtual, nunca el de tu PC.

## 0. Antes de empezar

| Qué | Detalle |
|---|---|
| **VMware Workstation Pro**, la última versión | Gratis; se descarga del portal de soporte de Broadcom con una cuenta gratuita. *Workstation Player* no sirve: no tiene TPM virtual. |
| La ISO y su `.sha256` | `out\GuildaOS-26H2-<id>.iso` y `out\GuildaOS-26H2-<id>.iso.sha256` |
| Espacio | 160 GB para el disco virtual (crece según se usa) |
| Memoria | la **mitad** de la de tu PC: 8 GB en un PC de 16 GB, 16 GB en uno de 32 ([compatibilidad](compatibilidad.md)) |

Comprueba la ISO antes de usarla:

```powershell
$iso = 'D:\GuildaPC\out\GuildaOS-26H2-final-vm.iso'
(Get-FileHash $iso -Algorithm SHA256).Hash -eq (Get-Content "$iso.sha256").Split(' ')[0].ToUpper()
```

Tiene que salir `True`.

### Hyper-V en tu PC y la virtualización anidada

Si en tu PC está activo Hyper-V, o la *Integridad de memoria* / *Aislamiento del núcleo* (VBS), VMware
funciona encima del hipervisor de Windows. En ese modo **no hay virtualización anidada**: dentro de la
VM no arrancarán ni Hyper-V ni WSL2, que vienen en el perfil `full`.

- **No desactives** la integridad de memoria, VBS ni Hyper-V de tu PC para esto: son protecciones de tu
  equipo.
- Prueba en VMware todo lo demás. Para Hyper-V y WSL2 dentro de la VM, usa la VM de Hyper-V con
  `-NestedVirtualization` ([Construir la ISO final](iso-final.md#5-iso-para-la-vm-y-prueba)).
- En ese caso, deja **desmarcada** la opción *Virtualize Intel VT-x/EPT or AMD-V/RVI* (paso 2). Marcada,
  VMware muestra el error *Virtualized Intel VT-x/EPT is not supported on this platform*.

## 1. Crear la VM

En VMware: **File → New Virtual Machine… → Custom (advanced)**.

| Pantalla | Qué elegir | Por qué |
|---|---|---|
| Hardware compatibility | la más reciente de la lista | firmware y TPM actuales |
| Guest Operating System Installation | **I will install the operating system later** | *Easy Install* añade su propio archivo de respuestas, que chocaría con el `autounattend.xml` de la ISO |
| Guest Operating System | Microsoft Windows → **Windows 11 x64** | activa UEFI, Secure Boot y el TPM |
| Name / Location | `guilda-final`, en un disco con espacio | — |
| Encryption | **Only the files needed to support a TPM are encrypted** y una contraseña | el TPM virtual necesita cifrar al menos sus archivos; el disco virtual no se cifra |
| Firmware Type | **UEFI** con **Secure Boot** marcado | Windows 11 los exige |
| Processors | 1 procesador, 4 núcleos | — |
| Memory | 8192 MB en un PC de 16 GB (16384 MB en uno de 32 GB) | más deja al PC sin memoria; cierra programas antes de arrancarla |
| Network Type | **NAT** | el perfil `full` necesita internet (winget) |
| I/O Controller / Disk Type | los que propone (NVMe para Windows 11) | Windows los reconoce sin drivers |
| Disk | **Create a new virtual disk**, **160 GB**, *Store virtual disk as a single file*, sin *Allocate all disk space now* | crece según se usa |

Guarda la contraseña de cifrado en tu gestor de contraseñas: **sin ella la VM no se abre**.

Antes de pulsar *Finish*, en **Customize Hardware…**:

- **New CD/DVD** → *Use ISO image file* → tu `GuildaOS-26H2-…iso`, con *Connect at power on* marcado.
- Comprueba que aparece **Trusted Platform Module** y que solo hay **un** disco duro.
- **Processors**: *Virtualize Intel VT-x/EPT or AMD-V/RVI* marcado solo si tu PC **no** usa Hyper-V ni
  VBS (ver arriba).
- Puedes quitar *Sound Card* y *Printer*.

## 2. Comprobar el firmware antes de arrancar

En **VM → Settings → Options → Advanced**: *Firmware type* = **UEFI** y **Enable secure boot** marcado.
No desactives Secure Boot para que algo funcione: Windows 11 lo necesita, y GuildaOS no lo toca nunca.

## 3. Instalar

Pulsa **Power on this virtual machine**. La ISO para VM arranca sin "Press any key" (`-NoBootPrompt`),
borra el disco virtual y se instala sola. Solo te pide la contraseña de la cuenta, que es la que diste al
builder, y que la cambies en el primer inicio de sesión. Después corren, en orden, PowerShell 7, Python,
GuildaOS y el menú de perfiles. En el escritorio, elige un perfil en el menú (te recomienda uno según la
memoria de la VM) y acepta la ventana de UAC. El perfil `full` tarda bastante; deja la VM con red.

## 4. Comprobar

Haz la lista de [Construir la ISO final, «Qué comprobar»](iso-final.md#5-iso-para-la-vm-y-prueba) y,
además, en una PowerShell **como administrador** dentro de la VM:

```powershell
Confirm-SecureBootUEFI                     # True
(Get-Tpm).TpmReady                         # True
[System.Text.Encoding]::ASCII.GetString((Get-SecureBootUEFI db).bytes) -match 'Windows UEFI CA 2023'   # True en firmware actualizado
Get-Content C:\ProgramData\GuildaOS\logs\guildaos-install.log -Tail 5
```

Con Hyper-V activo en tu PC, es normal que fallen Hyper-V y WSL2 dentro de la VM (ver el paso 0).

## 5. Instantánea limpia

Cuando todo esté bien, **apaga Windows desde dentro** (no suspendas) y haz **VM → Snapshot → Take
Snapshot…** con el nombre `guilda-clean`. Para volver a ese punto: **VM → Snapshot → Revert to
Snapshot**. Con la VM apagada, la instantánea es completa y no guarda memoria en curso.

### VMware Tools (opcional)

No hacen falta para las pruebas: Windows ya trae drivers para el disco NVMe y la red. Si quieres
portapapeles compartido y ajuste de pantalla, haz antes la instantánea y luego usa **VM → Install
VMware Tools…**. Es software de VMware, ajeno a GuildaOS.

## Si algo falla

| Síntoma | Qué hacer |
|---|---|
| **Secure Boot violation** o la VM no arranca desde la ISO | La base de datos de Secure Boot de la VM no tiene el certificado *Windows UEFI CA 2023*, que usan los medios de 2026 (ADR-0006). Actualiza VMware Workstation a la última versión y **crea una VM nueva** (una VM nueva tiene NVRAM nueva). Si sigue igual, prueba la ISO en Hyper-V. **No desactives Secure Boot ni modifiques la ISO.** |
| *Virtualized Intel VT-x/EPT is not supported on this platform* | Tu PC usa Hyper-V o VBS: desmarca *Virtualize Intel VT-x/EPT or AMD-V/RVI* (paso 1) |
| *This PC can't run Windows 11* | Falta el TPM o Secure Boot: revisa el cifrado (paso 1) y el firmware (paso 2) |
| Setup pide datos que no esperabas | Se coló *Easy Install*: borra la VM y créala con *I will install the operating system later* |
| No encuentra disco donde instalar | Usa NVMe o SATA, no SCSI (para SCSI Windows necesita drivers de VMware) |
| GuildaOS o el perfil no se instalaron | igual que en [Construir la ISO final, «Si algo falla»](iso-final.md#si-algo-falla) |
| Has perdido la contraseña de cifrado | La VM no se puede abrir: bórrala y créala de nuevo |
