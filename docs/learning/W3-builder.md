# Nota de aprendizaje — W3: el builder de ISO

## Qué hemos hecho

- `builder/New-GuildaIso.ps1` y diez etapas (`builder/stages/01-verify` … `10-iso`) que convierten la ISO
  oficial en una ISO GuildaOS local ([ADR-0011](../decisions/0011-iso-builder-scope.md)).
- Las actualizaciones del Catálogo se integran con hash **y** firma comprobados; las *checkpoint* se
  dejan junto a la LCU para que DISM las aplique.
- El perfil se aplica en el **primer inicio de sesión** (`FirstLogonCommands`), no con
  `SetupComplete.cmd`, que Windows omite cuando el PC usa una clave OEM de firmware.
- Tests con DISM, montaje de ISO, descargas y `oscdimg` simulados: el pipeline entero se ejecuta en Linux en CI.

## Windows frente a Linux

| Paso | Windows | Linux | Concepto |
|---|---|---|---|
| Imagen del sistema | `install.wim` / `.esd` (archivo de ficheros con deduplicación, varias ediciones) | `squashfs` (Ubuntu live) | Una imagen de *archivos*, no de disco: se aplica a una partición |
| Modificar sin arrancar | DISM *offline servicing*: montar, añadir paquetes, quitar apps, desmontar `/Commit` | `chroot` sobre el `squashfs` desempaquetado | Cambias el sistema "en frío" |
| Actualizaciones | `.msu` (LCU acumulativa + SSU dentro + *checkpoints*) | paquetes `.deb` sueltos | Windows publica un paquete acumulativo al mes |
| Instalación desatendida | `autounattend.xml` en la raíz del medio | `autoinstall` (cloud-init) / preseed | Respuestas a las preguntas del instalador |
| Primera ejecución | `FirstLogonCommands` / `SetupComplete.cmd` | `cloud-init` runcmd / `firstboot` | Algo que corre una sola vez al terminar de instalar |
| ISO arrancable | `oscdimg` con `etfsboot.com` (BIOS) y `efisys.bin` (UEFI) | `xorriso` con `isolinux` / `grub` EFI | Una ISO "híbrida" lleva dos cargadores |
| Arranque seguro | Gestor de arranque firmado por Microsoft (CA 2011 → 2023) | `shim` firmado por Microsoft + GRUB firmado por la distro | Nunca tocamos el binario firmado |

## Cosas que hemos aprendido verificando

- **SetupComplete.cmd no corre con clave OEM**: Microsoft lo documenta. En un PC con la clave en el
  firmware, el perfil nunca se habría aplicado. De ahí los `FirstLogonCommands`.
- **Las checkpoint cumulative updates** (desde 24H2) obligan a instalar una LCU anterior antes de la
  actual. Basta con dejar los `.msu` en la misma carpeta.
- **`efisys_noprompt.bin`** quita el "Press any key to boot from CD" en UEFI: útil en VMs, peligroso en
  un PC (arrancaría la instalación sin querer si el USB sigue puesto). Por eso es una opción.
- **`/ResetBase`** hace la imagen más pequeña pero impide desinstalar actualizaciones: no lo usamos.

## Ejercicios

1. En la VM, monta la ISO original y la de GuildaOS y compara `Get-WindowsImage -ImagePath ...\install.wim`.
   ¿Cuántas ediciones tiene cada una? ¿Cuánto ocupan?
2. Con la imagen montada (`.\builder\New-GuildaIso.ps1 ... -To 3`), ejecuta
   `Get-AppxProvisionedPackage -Path work\<id>\mount` y localiza las apps que quitará la etapa 05.
   Desmonta con `Dismount-WindowsImage -Path work\<id>\mount -Discard`.
3. Abre `work\<id>\media\autounattend.xml`. Decodifica la contraseña (`[Text.Encoding]::Unicode.GetString([Convert]::FromBase64String(...))`)
   y explica por qué no hay que compartir la ISO.
4. Ejecuta `oscdimg` a mano con `efisys.bin` en vez de `efisys_noprompt.bin` y arranca la VM: ¿qué cambia?
5. Compara: en Ubuntu, `unsquashfs` + `chroot` + `apt remove` + `mksquashfs`. ¿Qué paso equivale a
   cada etapa del builder?
6. Pregunta de diseño: ¿por qué la etapa 04 comprueba el SHA-256 **y** la firma? ¿Qué ataque evita cada uno?
