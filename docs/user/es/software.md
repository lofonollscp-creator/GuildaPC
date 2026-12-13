# Instalar el software de GuildaOS (perfiles W2)

Requisitos: haber aplicado (o no) el perfil `base`, PowerShell 7 elevado y conexión a Internet.
**Pruébalo antes en la VM** ([guía](vm-de-pruebas.md)).

## Perfiles

| Perfil | Contenido |
|---|---|
| `essentials` | PowerShell 7, PowerToys, Git, 7-Zip, Sysinternals, WinDirStat, Everything, KeePassXC, VLC, **Claude Desktop**, Windows Sandbox |
| `web` | **Brave**, **Chrome**, Firefox, Thunderbird con políticas de privacidad. Opcionales: Tor Browser, yt-dlp |
| `office` | **Microsoft 365 Apps para empresas** (es-ES, en-US, ca-ES), SumatraPDF, GIMP, Inkscape. Opcionales: LibreOffice, Krita, Scribus, Obsidian, Joplin |
| `dev` | Incluye `essentials`. **VS Code con la telemetría desactivada por política**, Claude Code, herramientas de terminal, Python/uv, Node LTS, Go, Rust, Java 25, .NET 10, Podman, WSL2 con Ubuntu 26.04, Hyper-V. Opcionales: Build Tools, Visual Studio Community, JetBrains Toolbox, Docker Desktop, Ollama, llama.cpp |
| `lite` | `base` + `essentials` + `maintenance`. Para PCs de 8 GB |
| `standard` | `base` + `essentials` + `web` + `office`, sin desarrollo. Para PCs de 8 GB |
| `full` | `base` + `web` + `office` + `dev`. Mejor con 16 GB |
| `business` | `standard` + Teams + mantenimiento; las versiones nuevas de Windows esperan 30 días ([rendimiento](rendimiento.md)) |
| `gaming` | `lite` + Steam + mantenimiento ([rendimiento](rendimiento.md)) |
| `maintenance` | Sensor de almacenamiento por política. Lo incluyen `lite`, `standard`, `full`, `business` y `gaming` |

¿Cuál le va a tu PC? Lo dice [Compatibilidad](compatibilidad.md).

## Uso

```powershell
.\provisioning\Invoke-GuildaProvision.ps1 -Profile full -WhatIf     # qué se instalaría
.\provisioning\Invoke-GuildaProvision.ps1 -Profile full             # instalar
.\provisioning\Invoke-GuildaProvision.ps1 -Profile office -IncludeOptional office.libreoffice
.\provisioning\Invoke-GuildaProvision.ps1 -Profile dev -IncludeOptional '*'   # con todos los opcionales
.\provisioning\Invoke-GuildaProvision.ps1 -Undo                      # desinstala lo que instaló la última ejecución
```

- Todo sale del repositorio de **winget**, que comprueba el SHA-256 de cada instalador. No se
  añaden Chocolatey ni Scoop.
- Lo que ya tenías instalado no se toca, sea cual sea la versión. Para actualizar: `winget upgrade --all`.
- La primera vez se instala el módulo `Microsoft.WinGet.Client` desde la PowerShell Gallery.

## Microsoft 365

Se instala con la Office Deployment Tool (64 bits, Canal actual), sin Teams, Skype Empresarial ni
Publisher (retirado en 2026). **No se activa nada**: abre Word e inicia sesión con tu cuenta de
trabajo o del centro educativo. GuildaOS deja los datos de diagnóstico de Office en *Ninguno* y
desactiva las experiencias conectadas opcionales, las encuestas y "Enviar comentarios"; la
coautoría y OneDrive siguen funcionando. La configuración usada queda en
`%ProgramData%\GuildaOS\office\configuration.xml`.

## Navegadores y VS Code

Brave (sin Rewards, Wallet, VPN, Leo ni analítica), Chrome (sin estadísticas ni "Enviar
comentarios") y Firefox (sin telemetría) mostrarán **"Gestionado por tu organización"**: así indica
Chromium que hay políticas. Compruébalas en `brave://policy` y `chrome://policy`. VS Code muestra
el ajuste de telemetría en gris: lo fija la política `TelemetryLevel = off`.

El navegador predeterminado lo eliges tú en Configuración > Aplicaciones > Aplicaciones
predeterminadas: Windows no permite cambiarlo por script de forma soportada.

## WSL y Ubuntu

`dev` activa la Plataforma de máquina virtual e instala Ubuntu 26.04 sin abrirla. Reinicia si te lo
pide y abre **Ubuntu 26.04** desde Inicio para crear tu usuario Linux. `-Undo` **no** borra la
distribución (perderías tus archivos); si quieres quitarla: `wsl --unregister Ubuntu-26.04`.

## Lista de aceptación (W2, en la VM)

1. `pwsh .\tools\software\Test-GuildaWinGetIds.ps1` → todos los ids encontrados.
2. Aplicar `full`; segunda ejecución: *Nothing to change*.
3. Abrir cada app al menos una vez; `claude doctor` sin errores.
4. `winget upgrade --all` sin errores.
5. Configuración > Windows Update > Buscar actualizaciones funciona.
