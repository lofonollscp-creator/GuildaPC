# GuildaOS (edición Windows 11) — Prompt maestro para Claude Code

> Especificación para construir **GuildaOS sobre Windows 11**: un Windows 11 personalizado con ofimática, desarrollo y pentesting, y con una capa de IA integrada capaz de modificar todo lo que Windows permite modificar (con control, trazabilidad y reversibilidad).
>
> Úsalo como `CLAUDE.md` o como prompt inicial en la raíz de un repositorio vacío. Es la versión Windows del documento de la edición Linux (Ubuntu 26.04 + KDE Plasma) y comparte con ella el diseño de la capa de IA.

---

## 0. Instrucciones para Claude Code (léelas primero)

Eres el ingeniero principal de GuildaOS (edición Windows). Trabaja así:

1. **Empieza en modo plan.** Lee todo el documento, verifica los puntos marcados con ⚠️ VERIFICAR contra la realidad actual (versiones de Windows, nombres de paquetes de winget, herramientas, políticas de licencia) y presenta un plan breve antes de escribir código.
2. **Pregúntame las dudas sobre la marcha, en cada paso.** No asumas en silencio. Usa la herramienta de preguntas (`AskUserQuestion`) con opciones concretas y tu recomendación como primera opción. Pregunta siempre que:
   - haya una decisión de diseño con varias opciones razonables y consecuencias distintas;
   - algo de este documento sea ambiguo, contradictorio o ya no exista en la realidad (política, paquete, API, versión);
   - vayas a hacer algo **irreversible, costoso o con impacto de seguridad o de licencia** (eliminar componentes del sistema, desactivar protecciones, añadir fuentes de software de terceros, publicar, gastar créditos de API);
   - al **empezar cada hito** (confirmar alcance) y al **cerrarlo** (mostrar resultado y preguntar si ajustar algo antes de seguir).

   No preguntes por detalles triviales que se puedan cambiar en un minuto: decide, anótalo en el ADR/commit y sigue. Agrupa las dudas relacionadas en una sola pregunta (máx. 4 por ronda). Los valores por defecto de la sección 15 son una propuesta inicial, no decisiones cerradas.
3. **Entrega implementaciones completas y listas para producción**, no borradores: manejo de errores, logs, configuración, tests y documentación en cada módulo.
4. **Arquitectura modular**: cada componente en su propio directorio, con interfaz clara, tests propios y empaquetado independiente (MSI/MSIX o módulo de configuración).
5. **Avanza por hitos** (sección 11). Al cerrar cada hito: tests en verde, commit y resumen de lo hecho y lo pendiente.
6. **Nada de secretos en el repositorio ni en las imágenes generadas.** Ninguna API key preinstalada.
7. **Verifica antes de afirmar.** Si algo no existe tal como lo describo aquí, investígalo, elige la alternativa más segura y documenta la decisión en `docs/decisions/` (ADR corto).
8. **Idioma:** código, comentarios y commits en inglés; documentación de usuario en español e inglés; el sistema se entrega con idiomas `es-ES`, `ca-ES` y `en-US`.
9. **Todo lo que construyas se prueba primero en una máquina virtual** (Hyper-V o QEMU/KVM) y solo después se instala en un PC físico, siguiendo la ruta de promoción de la sección 16.7. Nunca instales una imagen nueva en hardware real sin pasar por VM, copia de seguridad y medio de recuperación.

---

## 1. Visión

GuildaOS (edición Windows) es un Windows 11 **AI-native**:

- Base: **Windows 11 oficial**, con la licencia del propio usuario.
- Software de serie: ofimática, navegación, correo, desarrollo y una suite de seguridad ofensiva/defensiva (nativa + WSL2 + laboratorio aislado).
- Un **asistente de IA presente en todo el sistema** (chat global, CLI, integración con Explorador, Terminal y bandeja) que puede inspeccionar y **modificar cualquier aspecto del sistema que Windows exponga**: configuración, políticas, paquetes, servicios, tareas, red, tema, scripts y el propio código de GuildaOS.
- **Agnóstico de proveedor**: Claude (primera clase), OpenAI/ChatGPT, Mistral, OpenRouter, Gemini, modelos locales (Ollama) y cualquier endpoint compatible con OpenAI.

---

## 2. Valoración honesta y decisiones técnicas

### 2.1 Límites de Windows (leer antes de diseñar)
- Windows es **código cerrado**: no se puede modificar el kernel, el shell ni los componentes del sistema "desde dentro" como en Linux. "Modificar todo con IA" significa **todo lo que Windows expone**: políticas, registro, CSP/MDM, PowerShell, DISM, servicios, tareas, Appx, características opcionales, WSL, Hyper-V, APIs de automatización de UI.
- Algunas partes de la interfaz (barra de tareas, menú Inicio) **no tienen API soportada** de personalización profunda. Prioridad de métodos: (1) política/CSP/PowerShell soportados → (2) registro documentado → (3) automatización de UI (UI Automation) → (4) mods de terceros inyectados en `explorer.exe`, **solo opt-in y marcados como no soportados**.
- Las actualizaciones de Windows pueden revertir o romper modificaciones agresivas. Por eso el diseño es **configuración declarativa reaplicable**, no parches a archivos del sistema.

### 2.2 Decisiones por defecto

| Decisión | Elección por defecto | Motivo / alternativa |
|---|---|---|
| Estrategia | **Capa sobre Windows 11 oficial** (Fase A: provisioning post-instalación) + **builder de ISO local** (Fase B) que aplica la capa a la ISO oficial **del propio usuario** | Es la única vía que respeta la licencia de Microsoft y sobrevive a las actualizaciones. **No se distribuye una ISO de Windows modificada.** |
| Versión | **Windows 11 Pro**, última versión estable (⚠️ VERIFICAR: versión actual —25H2/26H1/26H2—, fecha de fin de soporte, cambios en ISO/ESD) | Pro incluye Hyper-V, BitLocker, Windows Sandbox y directivas locales. Enterprise / IoT Enterprise LTSC requieren licencias de volumen (preguntar). |
| Config declarativa | **WinGet Configuration (DSC)** + módulos **PowerShell 7** + `LGPO.exe` para directivas (⚠️ VERIFICAR estado de Microsoft DSC v3) | Reaplicable, idempotente y versionable en git. |
| Software | **winget** (primario), **Chocolatey** y **Scoop** como complemento | Fuentes oficiales y con hashes. Fuente privada winget/Chocolatey propia para los paquetes `guilda-*`. |
| Imagen | **DISM** (servicing offline) + **Windows ADK** (`oscdimg`) + `autounattend.xml` | Herramientas oficiales de Microsoft para personalizar imágenes. |
| Lenguajes | **PowerShell 7 + .NET (LTS vigente)** para servicios y helpers privilegiados; **Python 3.12+** para el núcleo de IA y proveedores (compartido con la edición Linux); UI nativa | Las APIs de Windows (pipes con ACL, VSS, impersonación, servicios) se manejan mejor en .NET. |
| UI | **WinUI 3 / Windows App SDK** (alternativa: Tauri 2) → decidir en ADR | Aspecto nativo, atajos globales, bandeja, menú contextual moderno. |
| Linux dentro de Windows | **WSL2** (Ubuntu 26.04 + Kali) | Pentesting y desarrollo con herramientas Linux sin salir de Windows. |
| Reversibilidad | **Puntos de restauración + VSS + export de registro + git (config-as-code)** | Equivalente práctico a btrfs+snapper (ver 8.5). |

---

## 3. Principios no negociables

1. **Reversibilidad**: toda acción de la IA que modifique el sistema va precedida de punto de restauración / copia VSS / export de registro y de un commit en el repositorio de configuración.
2. **Trazabilidad**: log de auditoría append-only con cadena de hashes (quién/qué modelo, prompt resumido, herramienta, argumentos, diff, resultado, punto de restauración asociado), además de un canal propio del Registro de eventos de Windows.
3. **Separación de privilegios**: el agente **no corre como administrador ni SYSTEM**. Las acciones privilegiadas pasan por `GuildaPrivSvc`, un servicio mínimo con política explícita.
4. **Autonomía configurable por el usuario**, desde "pregunta siempre" hasta "administrador libre" (opt-in explícito).
5. **Lista de "nunca"**, solo editable manualmente por un administrador, jamás por la IA: desactivar Microsoft Defender/Firewall/UAC/SmartScreen/BitLocker/Secure Boot/VBS-HVCI, borrar el Registro de eventos, tocar `bcdedit`/arranque, SAM/LSA/credenciales, formatear o reparticionar discos, claves SSH, contraseñas.
6. **Contenido no confiable = datos, no órdenes** (web, correo, PDFs, logs, nombres de archivo): nunca origen de acciones privilegiadas sin confirmación humana.
7. **Local-first opcional**: debe funcionar con un modelo local (Ollama) sin enviar nada a la nube.
8. **Sin telemetría propia** y **sin eludir licencias**: nada de activadores, cracks, KMS no oficiales ni modificación de comprobaciones de licencia.

---

## 4. Arquitectura general

```
┌────────────────────────────────────────────────────────────────┐
│ UI: Chat global (WinUI 3) · Atajo global · Bandeja · CLI       │
│ `guilda` · Módulo PowerShell · Menú contextual del Explorador  │
└──────────────┬─────────────────────────────────────────────────┘
               │ Named pipe / localhost (solo usuario)
┌──────────────▼─────────────────────────────────────────────────┐
│ guilda-core (proceso de usuario, sin privilegios)              │
│ · Orquestador de agentes y sesiones                            │
│ · Proveedores (Claude, OpenAI, Mistral, OpenRouter, Gemini,    │
│   Ollama, OpenAI-compatible)                                   │
│ · Registro de herramientas + motor de políticas                │
│ · Contexto del sistema (hardware, apps, políticas, eventos)    │
└───────┬─────────────────────────────┬──────────────────────────┘
        │ Named pipe con DACL         │ MCP (stdio / pipe)
┌───────▼──────────────┐     ┌────────▼───────────────────────────┐
│ GuildaPrivSvc        │     │ guilda-mcp (servidor MCP)          │
│ (servicio, mínimo    │     │ expone el sistema a Claude Code y  │
│ privilegio)          │     │ a cualquier cliente MCP            │
│ checkpoint+audit+exec│     └────────────────────────────────────┘
└───────┬──────────────┘
┌───────▼────────────────────────────────────────────────────────┐
│ System Restore · VSS · export de registro · repo git de config │
│ Auditoría: %ProgramData%\GuildaOS\audit + canal EventLog       │
└────────────────────────────────────────────────────────────────┘
```

---

## 5. Estructura del repositorio (modular)

```
guildaos-windows/
├── CLAUDE.md                      # este documento (resumen operativo)
├── README.md
├── docs/
│   ├── decisions/                 # ADRs
│   ├── user/{es,en}/
│   └── security/threat-model.md
├── provisioning/                  # FASE A: capa sobre Windows oficial
│   ├── Invoke-GuildaProvision.ps1 # orquestador idempotente, con -WhatIf
│   ├── profiles/                  # base, office, dev, pentest, full (*.dsc.yaml)
│   ├── policies/                  # plantillas LGPO / CSP / registro por perfil
│   ├── debloat/                   # listas de Appx y características por perfil
│   ├── branding/                  # fondos, tema, iconos, pantalla de bloqueo
│   └── unattend/                  # autounattend.xml parametrizado
├── builder/                       # FASE B: builder de ISO (se ejecuta en Windows)
│   ├── New-GuildaIso.ps1
│   ├── stages/                    # 01-verify … 10-iso (una etapa = un script)
│   └── manifests/                 # hashes esperados, actualizaciones a integrar
├── packages/                      # componentes propios (MSI/MSIX/módulos)
│   ├── Guilda.Base · Guilda.Desktop · Guilda.Office · Guilda.Web
│   ├── Guilda.Dev · Guilda.Pentest · Guilda.AI · Guilda.Welcome
├── src/
│   ├── guilda-core/               # núcleo IA + proveedores + tools + políticas
│   ├── guilda-privsvc/            # servicio privilegiado (.NET)
│   ├── guilda-ui/                 # chat, bandeja, atajos, shell extension
│   ├── guilda-cli/                # comando `guilda` + módulo PowerShell
│   └── guilda-mcp/                # servidor MCP
├── tests/ (unit · integration · e2e-vm)
├── tools/                         # lint, release, firma
└── .github/workflows/             # CI en runners Windows
```

Fuente de paquetes propia (hito final): feed winget privado (REST source) y/o feed Chocolatey interno para publicar los `Guilda.*` y permitir actualizaciones.

---

## 6. Identidad del sistema

- **Marca**: "Windows" y los logotipos de Microsoft son marcas de Microsoft. GuildaOS se presenta como *"una capa de personalización para Windows 11"*, nunca como un Windows alternativo. ⚠️ VERIFICAR las directrices de marca vigentes.
- Branding propio: fondo, tema claro/oscuro, iconos, pantalla de bloqueo, imagen de cuenta, pantalla de bienvenida, información de OEM (`Settings > System > About` mediante claves OEM documentadas).
- **Privacidad por defecto**, solo con mecanismos soportados: nivel mínimo de datos de diagnóstico que permita la edición, sin experiencias personalizadas ni anuncios/sugerencias, Recall y Copilot **desactivados/eliminados** con políticas y características opcionales, OneDrive opcional. Eliminar Edge solo si el usuario lo pide y la región lo permite (⚠️ VERIFICAR requisitos del EEE y su impacto en WebView2 y Windows Update).
- **Cuenta local** en la instalación mediante `autounattend.xml` (`LocalAccounts`), no con trucos de bypass del OOBE. ⚠️ VERIFICAR el comportamiento de las compilaciones actuales.
- **Requisitos de hardware** (TPM 2.0, Secure Boot, CPU compatible): no se eluden por defecto. Si el usuario quiere instalar en hardware no compatible, preguntar y documentar que Microsoft no lo soporta.

---

## 7. Catálogo de software (perfiles)

Cada perfil es un archivo WinGet Configuration + paquetes `Guilda.*`. Verifica los IDs reales de winget y sustituye lo que no exista.

### 7.1 `Guilda.Base`
Windows Terminal, PowerShell 7, PowerToys (FancyZones, PowerToys Run, Keyboard Manager), 7-Zip, Git for Windows, Sysinternals Suite, WinDirStat, Everything, KeePassXC, VLC, drivers y firmware del fabricante, **WSL2** (`wsl --install`), Windows Sandbox, BitLocker activado cuando el hardware lo permita, Windows Update con políticas razonables (periodo activo, reinicios controlados), copias con Historial de archivos o herramienta equivalente.

### 7.2 `Guilda.Desktop`
Tema oscuro/claro propio, fuentes (Inter, JetBrains Mono, Noto), diseño de menú Inicio/barra de tareas dentro de lo soportado (⚠️ VERIFICAR), PowerToys con atajos preconfigurados, widgets/noticias desactivados, ajustes del Explorador (extensiones visibles, vista de carpeta, ruta completa), mods de shell de terceros **opcionales** (Windhawk, ExplorerPatcher; no soportados).

### 7.3 `Guilda.Office`
LibreOffice (+ idiomas es/ca y diccionarios), visor de PDF (SumatraPDF u Okular vía winget), GIMP, Inkscape, Krita (opcional), Scribus (opcional), Thunderbird, Obsidian/Joplin (opcional).

### 7.4 `Guilda.Web`
Firefox, Thunderbird, **Chromium** (decidir y documentar: build de ungoogled-chromium, Chromium de un repositorio fiable, o Chrome/Brave como alternativa; ⚠️ VERIFICAR actualizaciones automáticas), Tor Browser (opcional), `yt-dlp` (opcional).

### 7.5 `Guilda.Dev`
- Base: Git, GitHub CLI, CMake, Ninja, LLVM/MSVC Build Tools (Visual Studio Build Tools), `jq`, `yq`, `ripgrep`, `fd`, `fzf`, Neovim, `shellcheck`, `direnv` (WSL).
- Lenguajes: Python (`uv`, `pipx`), Node.js LTS, Go, Rust (`rustup`), OpenJDK LTS, .NET SDK LTS.
- Contenedores/VMs: **Podman Desktop** (por defecto) o Docker Desktop (⚠️ VERIFICAR su licencia para uso empresarial), Hyper-V, WSL2 con Ubuntu 26.04 (⚠️ VERIFICAR disponibilidad de la distro).
- Editores: **VS Code** (o VSCodium), JetBrains Toolbox (opt-in), Visual Studio Community (opt-in, ⚠️ VERIFICAR licencia).
- Bases de datos cliente: DBeaver, `sqlite3`, clientes de PostgreSQL/MariaDB.
- IA para desarrollo: **Claude Code** (instalación nativa en Windows vigente ⚠️ VERIFICAR), Ollama (opt-in), llama.cpp (opt-in).

### 7.6 `Guilda.Pentest` (estilo Kali, por perfiles)
**Aviso legal obligatorio** en el primer arranque del perfil y en la documentación: solo para sistemas propios o con autorización expresa. Ningún servicio ofensivo se activa por defecto.

Estrategia en 3 niveles:
1. **WSL2 + Kali** (distro oficial de Kali para WSL, con `kali-tools-top10` o metapaquetes a demanda) y/o contenedores. Es la vía principal para el catálogo completo de herramientas Linux.
2. **Herramientas nativas de Windows**, versiones fijadas y verificadas (hash/firma) mediante un manifiesto declarativo (`tools.toml`): Nmap + Npcap, Wireshark, Burp Suite Community, OWASP ZAP, Ghidra, x64dbg, System Informer, Sysinternals, Hashcat, John the Ripper, Metasploit Framework (instalador oficial), `nuclei`, `ffuf`, `httpx`, `subfinder`, `amass` (Go), `impacket`, `netexec`, `bloodhound` (pipx), `pwntools`. Opcional: **Commando VM** / **FLARE-VM** como VM dedicada (⚠️ VERIFICAR su estado y requisitos).
3. **Laboratorio aislado**: VM de Hyper-V con red `Private`/`Internal`, objetivos vulnerables (Metasploitable, DVWA) y checkpoints. Nunca en el host.

**Microsoft Defender**: muchas herramientas se detectan como malware. **No se desactiva Defender.** Si hace falta, se propone una **exclusión acotada a una carpeta** (`C:\GuildaLab`) únicamente dentro del perfil Laboratorio (VM), con confirmación explícita (T3), y se registra en la auditoría.

### 7.7 `Guilda.AI`
`guilda-core` (Python embebido y aislado en `C:\Program Files\GuildaOS\runtime`), `GuildaPrivSvc`, UI, CLI + módulo PowerShell `GuildaAI`, `guilda-mcp`, almacén de claves en **Windows Credential Manager** (o DPAPI), Whisper local opcional.

---

## 8. Capa de IA — especificación

### 8.1 Proveedores (módulo `guilda_core.providers`)
Misma interfaz que en la edición Linux (se reutiliza el código):

```python
class Provider(Protocol):
    name: str
    capabilities: Capabilities   # tools, vision, streaming, ctx_window, json_mode
    async def chat(self, messages, tools=None, stream=True, **opts) -> AsyncIterator[Event]: ...
    async def count_tokens(self, messages) -> int: ...
    async def list_models(self) -> list[ModelInfo]: ...
```

Implementaciones iniciales: **Anthropic (Claude)**, **OpenAI**, **Mistral**, **OpenRouter**, **Google Gemini**, **Ollama**, **OpenAI-compatible genérico**.

Requisitos:
- Esquema unificado de herramientas traducido a cada API; streaming, cancelación, reintentos con backoff, timeouts y límites de tasa.
- Enrutado por tarea y **fallback** entre proveedores; contabilidad de tokens/coste por sesión.
- Config en `%ProgramData%\GuildaOS\core.toml` (sistema) y `%APPDATA%\GuildaOS\core.toml` (usuario).
- **Claves** en Credential Manager/DPAPI, nunca en texto plano ni en variables de entorno persistentes.
- Añadir un proveedor = un archivo + registro por entry-point; documentar "Cómo añadir un proveedor".

### 8.2 Claude como asistente de primera clase
- Proveedor Anthropic por defecto en el asistente (herramientas, visión con capturas opt-in, contexto largo).
- **Claude Code** preinstalado y configurado: `CLAUDE.md` del sistema con instrucciones para modificar GuildaOS de forma segura, y `guilda-mcp` registrado como servidor MCP por defecto.
- Skills en `%ProgramData%\GuildaOS\skills\` (cambiar tema, políticas, paquetes, red, WSL, reconstruir ISO, crear paquetes propios…).
- Inicio de sesión del usuario con su propia cuenta/API key desde el asistente de bienvenida (⚠️ VERIFICAR términos y flujo de autenticación vigentes).

### 8.3 Herramientas del agente (tools)
Cada herramienta declara: nombre, esquema JSON, **nivel de riesgo (T0–T3)**, si es reversible, si requiere privilegios y cómo se previsualiza (dry-run/diff).

| Categoría | Ejemplos |
|---|---|
| Ficheros | `fs.read/list/search/write/patch` (con diff), `fs.move`, `fs.delete` (a Papelera) |
| Shell | `pwsh.exec` (sandbox con límites de tiempo/salida; con privilegios solo vía `GuildaPrivSvc`), `wsl.exec` |
| Paquetes | `winget.search/install/uninstall/upgrade`, `choco.*`, `source.add` (con firma/hash) |
| Servicios y tareas | `service.status/start/stop/config`, `schtasks.create/list`, `eventlog.query` |
| Escritorio y ajustes | `settings.get/set` (CSP/política/registro soportado), `theme.apply`, `wallpaper.set`, `powertoys.configure`, `startup.manage`, `uia.act` (UI Automation, último recurso) |
| Red | `net.status`, `wifi.connect`, `firewall.rule` (New-NetFirewallRule), `dns.set`, `hosts.edit` |
| Sistema | `features.enable/disable` (DISM/Optional Features), `appx.manage`, `gpo.set` (LGPO), `wsl.manage`, `hyperv.manage`, `drivers.query`, `disk.usage`, `restorepoint.create/list/rollback` |
| Auto-modificación | `self.edit_source` (repo GuildaOS), `package.build` (MSI/MSIX/módulo), `iso.rebuild`, `self.update` |
| Contexto | `screen.capture` (opt-in), `clipboard.read`, `selection.read`, `window.list` |
| Web | `web.fetch`/`web.search` (resultado marcado como **no confiable**) |
| MCP | cliente MCP para servidores externos (navegador, GitHub, etc.) |

### 8.4 Política de autonomía (motor de políticas)
- **T0 – Lectura**: automático.
- **T1 – Cambios de usuario reversibles** (tema, atajos, PowerToys, dotfiles, ajustes de HKCU): automático con undo.
- **T2 – Cambios de sistema** (paquetes, servicios, políticas, HKLM, características): muestra **diff + plan** y pide aprobación; el usuario puede promover categorías concretas a automático.
- **T3 – Destructivo/crítico** (particiones, arranque, usuarios/contraseñas, firewall/Defender/UAC, exclusiones de antivirus, borrado fuera de lista blanca): confirmación explícita siempre; la lista "nunca" queda bloqueada.

Perfiles: `Cauteloso` (defecto) · `Equilibrado` · `Autónomo` · `Administrador libre` (opt-in con aviso claro, siempre con punto de restauración + auditoría). Política declarativa en `%ProgramData%\GuildaOS\policy.d\*.toml`, validada y con tests.

### 8.5 `GuildaPrivSvc` (servicio privilegiado) y reversibilidad
- Servicio de Windows con **mínimo privilegio** (cuenta de servicio dedicada o virtual, lista de privilegios restringida con `sc privs`, SID de servicio restringido), instalado en `C:\Program Files\GuildaOS` con ACL solo-administrador y **firma de código** en todos los binarios (⚠️ VERIFICAR opciones vigentes de firma, p. ej. Trusted Signing).
- Comunicación por **named pipe con DACL** que solo admite al grupo `GuildaUsers`; se valida identidad del cliente por suplantación (`ImpersonateNamedPipeClient`) y SID.
- Equivalente a polkit: la política propia decide; si la acción requiere elevación real del usuario, se delega en **UAC** (nunca se simula ni se salta).
- Antes de cada operación T2/T3: **punto de restauración** (`Checkpoint-Computer`) o, si no aplica, copia VSS de las rutas afectadas + `reg export` de las claves afectadas + commit en el repo de configuración. Registra en auditoría, ejecuta, valida y devuelve el diff. ⚠️ VERIFICAR limitaciones de System Restore (frecuencia mínima, no revierte datos de usuario) y documentarlas.
- Operaciones como **API tipada**, no "ejecuta este string como administrador"; el modo shell con privilegios existe solo en el perfil `Administrador libre`.
- Rollback: `guilda rollback <id>` y desde la UI. En el perfil Laboratorio/VM, además checkpoints de Hyper-V.
- La IA **no puede** modificar su propia política, el servicio ni la lista "nunca" (ACL de administrador + WDAC/AppLocker sobre el directorio de instalación).

### 8.6 Chat disponible en todo el sistema
- **Atajo global** (por defecto `Ctrl+Alt+Space`, configurable; evitar combinaciones reservadas de Windows) que abre un chat flotante.
- **Aplicación WinUI 3** con historial, sesiones, selector de modelo/proveedor, adjuntos, vista de herramientas ejecutadas y botones **Aprobar/Rechazar/Deshacer**; dictado local opcional (`whisper.cpp`).
- **Icono de bandeja** con estado del agente y acceso rápido.
- **Menú contextual del Explorador** ("Preguntar a Guilda") sobre archivos y carpetas, implementado con `IExplorerCommand` y paquete MSIX *sparse*; también sobre texto seleccionado mediante el atajo.
- **CLI**: `guilda "instala docker y configúralo"`, `guilda chat`, `guilda do --dry-run …`, `guilda undo`, `guilda log`, `guilda provider add …`.
- **Terminal**: módulo PowerShell `GuildaAI` con atajo PSReadLine (`Ctrl+G` convierte lenguaje natural en comando; explicar el último error); integración equivalente en bash/zsh dentro de WSL; perfil propio en Windows Terminal.
- Contexto automático opcional: app activa, selección, directorio actual, últimos errores del Registro de eventos.

### 8.7 `guilda-mcp`
Servidor MCP que expone, con el mismo motor de políticas, las herramientas del sistema para **Claude Code, Claude Desktop u otros clientes MCP**. Transporte stdio y named pipe; autenticación por usuario local.

### 8.8 Auto-modificación
- El código fuente de GuildaOS vive en un clon (`%USERPROFILE%\guildaos`) editable por la IA.
- Cambios persistentes = **módulo de configuración o paquete local** (`Guilda.Local.*`) registrado en git, exportable y reutilizable por el builder (`guilda iso rebuild`).
- Las actualizaciones de GuildaOS **no pisan** los cambios del usuario: capa de *overrides* en `%ProgramData%\GuildaOS\overlay` y resolución de conflictos con diff asistido por IA.

---

## 9. Instalación, imagen y primer arranque

**Fase A – Provisioning (primer hito funcional):** instalar Windows 11 oficial → ejecutar `Invoke-GuildaProvision.ps1 -Profile <perfil>` (idempotente, con `-WhatIf` y registro completo) → reinicio → asistente de bienvenida.

**Fase B – Builder de ISO (se ejecuta en Windows, con la ISO oficial del usuario):**
1. `01-verify`: comprobar la ISO contra los hashes oficiales publicados por Microsoft (manifiesto en `builder/manifests`).
2. `02-extract`: extraer la ISO a un directorio de trabajo.
3. `03-mount`: montar `install.wim`/`install.esd` (índice de la edición elegida) con DISM.
4. `04-updates`: integrar la última actualización acumulativa y la de .NET desde el Catálogo de Microsoft Update, verificando firma (⚠️ VERIFICAR procedimiento y orden de servicing vigentes).
5. `05-debloat`: eliminar paquetes Appx aprovisionados y características según el perfil. **No** eliminar componentes de servicing, Windows Update, Defender ni WebView2.
6. `06-inject`: copiar `provisioning/` y paquetes a `C:\ProgramData\GuildaOS`, `SetupComplete.cmd`, y editar la **colmena de usuario por defecto** (`reg load`) para tema y ajustes.
7. `07-unattend`: generar `autounattend.xml` (idioma, particionado UEFI/GPT, cuenta local, OOBE reducido, `FirstLogonCommands`).
8. `08-cleanup`: `DISM /Cleanup-Image /StartComponentCleanup` (preguntar antes de usar `/ResetBase`, porque impide desinstalar actualizaciones).
9. `09-export`: desmontar, confirmar cambios y exportar el WIM/ESD.
10. `10-iso`: `oscdimg` → ISO híbrida BIOS+UEFI. **No se modifica el gestor de arranque firmado**, para conservar Secure Boot (⚠️ VERIFICAR la transición de certificados de Secure Boot de Microsoft y su efecto en medios de instalación).

El resultado se guarda **localmente** y queda para uso del propietario de la licencia (ver sección 13).

**Primer arranque (guilda-welcome):** proveedor de IA, introducir/autenticar clave (Credential Manager), nivel de autonomía, modelo local opcional, aviso legal del perfil pentest. El sistema debe ser **usable sin IA configurada**.

---

## 10. Seguridad y modelo de amenazas

Documentar en `docs/security/threat-model.md` y cubrir con tests:

1. **Prompt injection** (web, correo, documentos, nombres de archivo, salida de comandos): etiquetado de procedencia; acciones T2/T3 originadas en contenido no confiable requieren confirmación humana indicando el origen.
2. **Exfiltración**: nada de archivos/secretos a proveedores sin que el usuario lo vea; filtro de secretos (claves SSH, `.env`, tokens, almacén de credenciales) antes de enviar contexto; modo "solo local".
3. **Escalada de privilegios** vía `GuildaPrivSvc`: validación estricta de argumentos, rutas canónicas (anti traversal, junctions, symlinks, *reparse points* y alternate data streams), sin interpolación de shell, canal con DACL y comprobación de SID.
4. **Cadena de suministro**: fuentes de software con hash/firma verificados, versiones fijadas, firma de código de los binarios propios, SBOM por build.
5. **Persistencia/abuso**: la IA no modifica su política, el servicio, la lista "nunca" ni las protecciones del sistema (WDAC/AppLocker + ACL).
6. **Protecciones de Windows siempre activas**: Defender, SmartScreen, Firewall, UAC, BitLocker, Secure Boot, VBS/HVCI. Cualquier excepción es T3, acotada y auditada.
7. **Pentest**: el modo ofensivo requiere confirmar alcance y autorización; la IA no ataca objetivos fuera del alcance declarado, que se registra en la auditoría. Laboratorio solo en VM aislada.

---

## 11. Hitos y criterios de aceptación

| Hito | Contenido | Aceptación |
|---|---|---|
| **W0** Entorno y ADRs | Repo, `justfile`/`psake`, VM de pruebas (Hyper-V/QEMU), ADRs (estrategia, edición, UI, lenguaje, licencias), verificación de ⚠️ | VM de Windows 11 reproducible desde la ISO oficial y snapshot limpio |
| **W1** Provisioning base | `Invoke-GuildaProvision.ps1`, perfil `base`, políticas de privacidad, branding, autounattend | Perfil aplicado en VM limpia, idempotente (segunda ejecución sin cambios) y reversible |
| **W2** Software completo | Perfiles office, web, dev (sin IA), fuentes winget/choco con hashes | Todas las apps abren; `winget upgrade --all` limpio; Windows Update sigue funcionando |
| **W3** Builder de ISO | Etapas 01–10, tests en VM | ISO local arranca (BIOS/UEFI, Secure Boot), instala sin intervención y aplica el perfil en VM; guía y lista de comprobación de instalación en PC físico (sección 16.7) |
| **W4** guilda-core + CLI | Proveedores, sesiones, tools T0/T1, config, Credential Manager | `guilda chat` funciona con Claude, OpenAI, Mistral, OpenRouter y Ollama; tests con mocks |
| **W5** GuildaPrivSvc + políticas | Servicio, pipe con DACL, puntos de restauración, auditoría, rollback | Cambios T2 aprobados y revertidos con `guilda undo`; tests de políticas y fuzzing de argumentos |
| **W6** UI global | Chat WinUI 3, atajo global, bandeja, menú del Explorador, módulo PowerShell | Chat accesible desde cualquier app; aprobar/rechazar/deshacer desde la UI |
| **W7** MCP + Claude Code | `guilda-mcp`, `CLAUDE.md` del sistema, skills | Claude Code administra el sistema vía MCP respetando políticas |
| **W8** Pentest | Perfiles, `tools.toml`, WSL Kali, laboratorio Hyper-V, avisos legales | Instalador verifica hashes; laboratorio aislado funcional; Defender sin desactivar |
| **W9** Auto-modificación | Paquetes/módulos locales, overlays, `iso rebuild` | La IA añade una función, la empaqueta y reconstruye una ISO local que la incluye |
| **W10** Hardening y release | Threat model, pruebas de seguridad, docs es/en, CI, feed de paquetes | Release candidate con instaladores firmados, checksums, changelog y guías |

---

## 12. Pruebas y calidad

- **Unitarias**: pytest (núcleo), xUnit/Pester (servicio y PowerShell); cobertura ≥90% en política y servicio privilegiado.
- **Integración**: servicio + puntos de restauración en VM; herramientas reales en entorno de prueba.
- **E2E en VM** automatizado: instalación desatendida, primer arranque, aplicación de perfiles, flujos de IA con proveedor simulado.
- **Seguridad**: path traversal con junctions/reparse points, inyección de argumentos, carreras TOCTOU, escenarios de prompt injection con corpus de pruebas.
- **Linters**: `PSScriptAnalyzer`, `ruff`, `mypy --strict`, analizadores de .NET.
- **CI** en runners Windows (GitHub Actions o local): build de paquetes, pruebas y artefactos; el build de ISO se ejecuta solo en máquinas del propietario de la licencia.
- Builds reproducibles en lo posible; versiones fijadas.

---

## 13. Legal y licencias (crítico en esta edición)

- **Windows no se redistribuye modificado, ni siquiera sin ánimo de lucro.** Modificar tu propia copia en local para aprender es lo que hace el builder; lo que la licencia de Microsoft no permite es publicar o compartir imágenes alteradas. Lo que se distribuye es el **código del builder y de la capa**; cada usuario aporta su ISO oficial y su licencia. ⚠️ VERIFICAR los términos de licencia vigentes y, si el uso será comercial o empresarial, consultarlo con un profesional del derecho/licencias.
- **Sin elusión de activación**: ni KMS no oficiales, ni activadores, ni parches a la comprobación de licencia.
- Uso empresarial: confirmar el tipo de licencia necesario (OEM, retail, volumen) y el de otros productos (Docker Desktop, Visual Studio, VS Code, JetBrains, Burp Pro).
- Generar `THIRD_PARTY_LICENSES` y SBOM (SPDX o CycloneDX) en cada build.
- Marca: ver sección 6; no usar marcas de Microsoft, Kali u otras como nombre de producto.
- Herramientas ofensivas: aviso de uso autorizado; sin payloads "listos para atacar" propios ni listas de objetivos.
- Licencia del código de GuildaOS: sugerida **GPL-3.0-or-later** o **Apache-2.0/MIT** según componente (decidir en ADR).

---

## 14. Entregables finales

1. Repositorio completo con la estructura de la sección 5.
2. Script de provisioning y perfiles, y builder de ISO documentado (la ISO la genera cada usuario con la suya).
3. Instaladores/paquetes firmados de todos los componentes `Guilda.*` y su feed.
4. Documentación de usuario (es/en), guía de desarrollo y guías "Añadir un proveedor / una herramienta / un perfil".
5. Threat model, SBOM e informe de pruebas.
6. `ROADMAP.md` (ARM64, más perfiles, tienda de skills, sincronización de configuración).

---

## 15. Decisiones abiertas (propuesta inicial; confirmar al empezar W0)

1. Estrategia: **capa sobre Windows oficial + builder local** (alternativa: solo provisioning).
2. Edición: **Windows 11 Pro** (alternativas: Enterprise / IoT LTSC con licencia de volumen).
3. Uso previsto: **académico, personal y no comercial**, sin publicar imágenes (ver sección 16; si cambia, replantear sección 13).
4. UI: **WinUI 3** (alternativa: Tauri 2).
5. Núcleo: **Python** compartido con la edición Linux + servicio en **.NET**.
6. Contenedores: **Podman Desktop** (alternativa: Docker Desktop según licencia).
7. Edge, Copilot, Recall y OneDrive: **Copilot y Recall fuera; Edge y OneDrive se conservan salvo petición expresa**.
8. Nivel de autonomía por defecto de la IA: **Cauteloso**.
9. Mods de shell de terceros (Windhawk, ExplorerPatcher): **desactivados**.
10. Arquitecturas: **x64** (ARM64 en roadmap).
11. Licencia del código: **a decidir en ADR**.

---

## 16. Modo aprendizaje (uso académico, no comercial)

El proyecto se plantea como **laboratorio de estudio** para comparar Windows y Linux. Esto es compatible con lo anterior: construir y modificar **localmente tu propia copia** de Windows para aprender es exactamente lo que hace el builder (sección 9, Fase B). Lo que sigue quedando fuera, aunque sea sin ánimo de lucro, es **publicar o compartir la imagen modificada** y **eludir la activación**.

1. **Licencia** (preguntar cuál usar): para un **PC físico de uso real**, licencia propia (la licencia digital del equipo o una clave legítima). La ISO de **evaluación de Windows 11 Enterprise** del Microsoft Evaluation Center es gratuita pero temporal, así que solo sirve para VM o pruebas puntuales (⚠️ VERIFICAR disponibilidad y condiciones vigentes). Sin activadores.
2. **Perfil `experimental`**: permite una eliminación de componentes más agresiva con DISM (al estilo de las imágenes "aligeradas" que circulan por internet, pero hecha por ti y entendiendo cada paso). Reglas: cada eliminación se hace con checkpoint previo, se documenta y se mide. Los componentes de servicing, Windows Update y seguridad **no se tocan** salvo que me lo pidas explícitamente para un experimento, y entonces Claude Code avisa de las consecuencias y vuelve a preguntar. **Siempre se valida primero en VM** y solo pasa a un PC físico cuando esa misma imagen ha superado las pruebas de la sección 16.7.
3. **Modo didáctico**: antes de ejecutar cada paso importante, Claude Code explica qué hace, qué cambia en el sistema y cuál es su equivalente en Linux (comando y concepto). Después de cada hito añade una nota en `docs/learning/`.
4. **Diario comparativo `docs/learning/windows-vs-linux.md`**, una tabla viva por área, con comandos equivalentes: arranque (UEFI→`bootmgr`→`winload` vs GRUB→kernel), inicio de servicios (SCM vs systemd), configuración (Registro y políticas vs `/etc` y dotfiles), paquetes (winget/MSI/Appx vs apt/dpkg), permisos (tokens, ACL, UAC vs UID/GID, `sudo`, polkit), sistemas de ficheros y snapshots (NTFS/ReFS, VSS vs ext4/btrfs, snapper), registros (Event Log/ETW vs journald), aislamiento (AppContainer, WDAC, VBS vs AppArmor, namespaces, cgroups), drivers, shell y WSL.
5. **Experimentos medibles** en `learning/metrics/`: scripts que registran antes y después de cada cambio el tamaño de la imagen, el tiempo de arranque, el uso de RAM en reposo y el número de procesos, servicios y tareas programadas. Los resultados se comparan con la edición Linux de GuildaOS.
6. **Ejercicios** al final de cada hito: 3-5 preguntas o prácticas para comprobar lo aprendido.
7. **Instalación en PC físico** (objetivo del proyecto, además de las VM). Pregúntame qué equipo es (marca/modelo, CPU, GPU, Wi-Fi, TPM, disco) antes de generar nada. Requisitos:
   - **Ruta de promoción**: toda imagen pasa por VM (instalación completa, Windows Update, reinicios, perfiles) antes de tocar hardware real. Si falla en VM, no se instala en físico.
   - **Antes de instalar**: copia de seguridad de los datos y imagen del sistema actual, **medio de recuperación** (USB de instalación oficial sin modificar) y, si hay BitLocker/cifrado de dispositivo, **clave de recuperación guardada fuera del equipo**. Verificar que el PC arranca desde USB y anotar la configuración UEFI.
   - **Preferible un disco dedicado** (o un equipo secundario) para el primer despliegue real; el equipo de diario solo después de una semana de pruebas.
   - **Controladores**: el builder inyecta (o el provisioning instala) los drivers del fabricante (chipset, almacenamiento, Wi-Fi/Ethernet, gráficos); si el controlador de almacenamiento o de red no está en la imagen, la instalación se detendría, así que se comprueba antes en `drivers/` y en la VM con los mismos controladores cuando sea posible.
   - **Arranque**: Secure Boot y TPM activados, cargador de arranque firmado sin tocar. Si el usuario quiere **doble arranque con la edición Linux de GuildaOS**, se instala Windows primero, se reduce la partición desde Windows y se documenta el orden de arranque (⚠️ VERIFICAR el comportamiento de BitLocker y de GRUB/shim con las actualizaciones de Secure Boot).
   - **Después de instalar**: comprobar Windows Update, Defender, BitLocker, controladores y rendimiento; crear punto de restauración y copia de la imagen funcional; registrar métricas y diferencias con la VM.
   - **Plan de vuelta atrás**: procedimiento documentado para restaurar la imagen anterior o reinstalar desde el medio oficial.
   - El perfil `experimental` en físico solo con confirmación expresa por componente, y nunca eliminando servicing, Windows Update ni seguridad.

---

## 17. Primer paso

Empieza por **W0**: verifica los puntos ⚠️, escribe los ADRs de estrategia, edición, UI y licencias, crea `docs/learning/windows-vs-linux.md` y monta una VM reproducible de Windows 11 desde la ISO oficial con un snapshot limpio. Presenta el plan de W0–W2 y **hazme las preguntas que necesites antes de escribir código**; después sigue preguntando sobre la marcha en cada paso, como indica la sección 0.
