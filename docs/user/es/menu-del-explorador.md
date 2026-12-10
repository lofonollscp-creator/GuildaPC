# Preguntar a Guilda desde el Explorador de archivos (W6b)

Haz clic derecho sobre uno o varios archivos o carpetas en el Explorador y elige **Ask Guilda**. Se abre la ventana de chat con los archivos adjuntos, lista para tu pregunta. Las carpetas no se adjuntan: su ruta se escribe en el cuadro de texto (ver [la ventana de chat](ventana-de-chat.md#adjuntar-archivos)).

La opción aparece en el menú principal de Windows 11, no solo en «Mostrar más opciones». Se pasan como máximo 64 elementos; los que no son archivos del disco (por ejemplo, un móvil que aparece en el Explorador) se ignoran.

No se envía nada hasta que pulsas **Send**.

## Estado: solo en la VM de pruebas

Windows solo muestra menús como este si vienen de un **paquete firmado**. Las versiones de GuildaOS se firmarán cuando la cuenta de Azure Artifact Signing del proyecto esté lista ([ADR-0019](../../decisions/0019-release.md)). Hasta entonces el menú se puede instalar **solo en una VM de pruebas**, con un certificado de prueba que el script crea en esa VM. El script se niega a ejecutarse en un PC físico.

### Instalar en la VM

Necesitas, dentro de la VM:

- el shell de GuildaOS compilado (ver [la ventana de chat](ventana-de-chat.md#instalación-de-momento-desde-el-repositorio));
- la DLL del Explorador compilada: `cargo build --release` en `src/guilda-ui/explorer` (Rust);
- el Windows SDK (trae MakeAppx y SignTool).

1. Copia `guilda_explorer.dll` (de `src/guilda-ui/explorer/target/release/`) y `guilda.ico` (de `provisioning/branding/generated/`) junto a `GuildaShell.exe`.
2. En un PowerShell 7 **elevado**, mira qué va a pasar y luego hazlo:

   ```powershell
   .\provisioning\explorer\Install-GuildaExplorerMenu.ps1 -InstallPath 'C:\ruta\a\la\carpeta\de\GuildaShell' -WhatIf
   .\provisioning\explorer\Install-GuildaExplorerMenu.ps1 -InstallPath 'C:\ruta\a\la\carpeta\de\GuildaShell'
   ```

3. Haz clic derecho sobre un archivo en el Explorador. Si no aparece la opción, reinicia el Explorador (Administrador de tareas → Explorador de Windows → Reiniciar).

El script crea el certificado «GuildaOS Test Signing (VM only)», con una clave privada que no se puede exportar, lo marca como de confianza en esa VM, firma el paquete y lo registra. Ni el certificado ni el paquete salen de la VM.

### Quitarlo

```powershell
.\provisioning\explorer\Install-GuildaExplorerMenu.ps1 -Uninstall
```

Quita el menú y las dos copias del certificado de prueba. Solo quita los certificados que creó el script.

## Conviene saber

- El código del menú se ejecuta en un proceso aparte de Windows (`dllhost.exe`), no dentro del Explorador, así que un fallo suyo no puede tumbar el Explorador.
- Solo lee qué elementos has seleccionado y arranca `GuildaShell.exe`. Si el shell ya está abierto, le pasa los archivos.
