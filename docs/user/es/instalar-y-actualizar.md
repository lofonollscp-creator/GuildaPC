# Instalar y actualizar GuildaOS (W10)

Desde la 1.0.0-rc.1, GuildaOS se distribuye como un **paquete de versión**: un zip por versión en la
página de *Releases* del proyecto en GitHub, con un fichero `SHA256SUMS` y un SBOM. Ya no hace falta clonar
el repositorio ni tener herramientas de desarrollo.

> Instálalo primero en la VM de pruebas ([guía](vm-de-pruebas.md)). La versión candidata **aún no está
> firmada**: Windows SmartScreen puede avisar. Comprueba la descarga como se explica abajo antes de
> ejecutar nada.

## 1. Qué necesitas

- Windows 11 con una cuenta de administrador.
- PowerShell 7.4 o posterior (`winget install Microsoft.PowerShell`).
- Python instalado **para todos los usuarios**, de la versión con la que se compiló la versión de GuildaOS.
  La indica `wheelhouse\python-version.txt` (3.14 en la 1.0.0-rc.1). El perfil `dev` lo instala; si no lo
  tienes, `-InstallPython` lo instala con winget.

## 2. Descargar y comprobar

Descarga de la página de la versión `GuildaOS-<versión>-win-x64.zip` y `SHA256SUMS`. En PowerShell:

```powershell
(Get-FileHash .\GuildaOS-1.0.0-rc.1-win-x64.zip -Algorithm SHA256).Hash.ToLower()
Get-Content .\SHA256SUMS
```

Los dos valores deben coincidir. Con la [CLI de GitHub](https://cli.github.com/) también puedes comprobar
**dónde se compiló**: la atestación demuestra que lo compilaron los runners de GitHub desde este repositorio.

```powershell
gh attestation verify .\GuildaOS-1.0.0-rc.1-win-x64.zip --repo lofonollscp-creator/GuildaPC
```

Después, descomprime el zip.

## 3. Instalar

Abre **PowerShell 7 como administrador** en la carpeta descomprimida:

```powershell
.\Install-GuildaOS.ps1 -WhatIf          # muestra lo que haría, sin cambiar nada
.\Install-GuildaOS.ps1                  # los componentes por defecto
.\Install-GuildaOS.ps1 -Component Chat, ClaudeCode    # añade partes opcionales
```

El instalador compara primero cada fichero con `manifest.json` y se detiene si algo no coincide. En una
versión firmada exige además que todos los ficheros estén firmados por un mismo editor.

| Componente | Por defecto | Qué instala |
|---|---|---|
| `Layer` | sí | Perfiles, el constructor de ISO y el validador de paquetes, en `%ProgramFiles%\GuildaOS` |
| `Runtime` | sí | `guilda`, `guilda-mcp` y el núcleo en su propio entorno de Python; `%ProgramFiles%\GuildaOS\bin` en el PATH |
| `PrivSvc` | sí | GuildaPrivSvc, para los cambios de sistema que apruebes ([guía](cambios-de-sistema.md)) |
| `Shell` | sí | El icono de la bandeja, Ctrl+Alt+Espacio y la ventana de chat ([guía](ventana-de-chat.md)) |
| `Terminal` | sí | El módulo GuildaAI: Ctrl+G en PowerShell ([guía](terminal.md)) |
| `Chat` | no | La ventana de chat Tauri |
| `ClaudeCode` | no | Herramientas y skills de GuildaOS para Claude Code ([guía](claude-code.md)) |

Otras opciones:

- `-Member ana, luis` elige quién puede usar GuildaPrivSvc; por defecto, tú.
- `-PythonPath C:\...\python.exe` usa un Python concreto.
- `-InstallPython` instala con winget el Python necesario.

Al terminar, abre una terminal nueva. Si te han añadido al grupo `GuildaUsers`, cierra sesión y vuelve a
entrar.

El menú del Explorador ("Preguntar a Guilda") **no** va en el paquete hasta que las versiones estén
firmadas ([por qué](menu-del-explorador.md)).

## 4. Actualizar

```powershell
guilda update --check     # muestra la versión instalada, la más nueva y el registro de cambios
guilda update             # descarga, comprueba, pregunta e instala con un aviso de UAC
```

Qué hace `guilda update`:

1. Lee las versiones del proyecto en GitHub.
2. Descarga el zip y lo compara con `SHA256SUMS`. Si tienes la CLI de GitHub, comprueba también la
   atestación de compilación.
3. Lanza el actualizador con **UAC**. El actualizador copia el zip a una carpeta en la que solo pueden
   escribir los administradores, vuelve a comprobar el hash y solo entonces instala, con los mismos
   componentes que ya tienes.

El instalador rechaza tres cosas:

- una versión **más antigua**, salvo que lo ejecutes tú con `-AllowDowngrade`;
- una versión **sin firmar** cuando ya hay una firmada instalada;
- una versión **firmada por otro editor**.

Ajustes en `core.toml`:

```toml
[update]
repo = "lofonollscp-creator/GuildaPC"   # de dónde salen las versiones
prerelease = false                      # ofrecer también versiones alpha/beta/rc
require_attestation = false             # rechazar las actualizaciones que la CLI de GitHub no pueda verificar
```

Mientras uses una versión preliminar, como la 1.0.0-rc.1, se te ofrecen igualmente las preliminares más
nuevas.

También puedes actualizar a mano: descarga el zip nuevo, compruébalo como en el paso 2 y ejecuta su
`Install-GuildaOS.ps1`.

## 5. Desinstalar

Desde la carpeta descomprimida, en PowerShell 7 como administrador:

```powershell
.\Install-GuildaOS.ps1 -Uninstall
```

Sirve el paquete de cualquier versión. Quita los programas, el servicio, los accesos directos y la entrada
del PATH, y **conserva tus datos**:

- los ajustes y el historial del asistente;
- el diario y el registro de auditoría;
- la capa de usuario (`%ProgramData%\GuildaOS\overlay`);
- tu repositorio de paquetes locales.

## 6. Dónde queda cada cosa

| Ruta | Qué |
|---|---|
| `%ProgramFiles%\GuildaOS` | Programas, la capa y `install.json` (versión, componentes y editor) |
| `%ProgramFiles%\GuildaOS\runtime` | El entorno de Python del asistente |
| `%ProgramData%\GuildaOS\updates` | Actualizaciones en curso (solo administradores) |
| `%LOCALAPPDATA%\GuildaOS\updates` | Descargas de `guilda update` |
