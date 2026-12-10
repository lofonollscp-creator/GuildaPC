# Plan W0–W2

## W0 — Entorno y ADRs ✅ (código) · ⏳ (ejecución en VM, la haces tú)

- [x] Repositorio, licencias mixtas, `CLAUDE.md`, `build.ps1`, CI (Linux + Windows)
- [x] ADR 0001–0008 y registro de verificación de los ⚠️
- [x] VMs reproducibles: módulo Hyper-V y script QEMU/KVM, con verificación del hash de la ISO, Secure Boot, TPM 2.0 y una base limpia
- [x] Métricas de referencia, diario Windows vs Linux, nota W0 con ejercicios
- [ ] **Tú:** descargar la ISO de evaluación, crear la VM, instalar Windows, guardar `guilda-clean` y tomar las métricas `w0-clean`

## W1 — Provisioning base ✅ (código) · ⏳ (aceptación en VM)

Hecho: motor con diario y undo (ADR-0009), perfil `base`, branding con tus recursos, generador de `autounattend.xml`, docs es/en y nota W1. Pendiente en la VM: idempotencia real, cuenta local en 26H2, Windows Update intacto y métricas `w1-base`.

Plan original:

1. `provisioning/Invoke-GuildaProvision.ps1`: orquestador idempotente (`-Profile`, `-WhatIf`, log, informe de cambios, detección de deriva).
2. Módulo `Guilda.Provision` con recursos `Get/Test/Set` (registro, políticas, Appx, características opcionales).
3. Perfil `base.dsc.yaml` (DSC v3): privacidad por defecto (diagnóstico mínimo; sin anuncios ni experiencias personalizadas; Copilot y Recall fuera), Explorador (extensiones visibles, ruta completa), Windows Update con horas activas y reinicios controlados.
4. Branding: fondo, tema claro/oscuro, información de OEM, pantalla de bloqueo, todo con métodos soportados.
5. `unattend/autounattend.xml` parametrizado (idiomas es-ES/ca-ES/en-US, UEFI/GPT, `LocalAccounts`). **Primera prueba: confirmar que la cuenta local sigue funcionando en 26H2.**
6. Reversibilidad: export del registro y lista de cambios antes de aplicar; `-Undo` con el último informe.
7. Aceptación: perfil aplicado en la VM limpia, segunda ejecución sin cambios, reversible, Windows Update funcionando. Métricas `w1-base` comparadas con `w0-clean`.

## W2 — Software completo ✅ (código) · ⏳ (aceptación en VM)

Hecho: tipos `WinGetPackage`, `OfficeC2R` y `WslDistribution` con diario y undo (ADR-0010); perfiles `essentials`, `web`, `office`, `dev`, `full`; Brave, Chrome, VS Code con telemetría desactivada por política, Claude Desktop, Microsoft 365 Apps para empresas; comprobador de ids y exportador DSC v3. Pendiente en la VM: ids de winget, `ca-es` en Office, políticas en `brave://policy`/`chrome://policy`/VS Code, todas las apps abren, `winget upgrade --all` limpio y Windows Update intacto.

Plan original:

1. Perfiles `office`, `web` y `dev` (sin IA) en DSC v3, con IDs de winget verificados uno a uno.
2. Manifiesto de versiones fijadas y hashes para lo que no viene de winget.
3. WSL2 con Ubuntu 26.04, Podman Desktop, VS Code, toolchains (Python/uv, Node LTS, Go, Rust, OpenJDK, .NET).
4. Claude Code nativo (`irm https://claude.ai/install.ps1 | iex`), verificado con `claude doctor`.
5. Aceptación: todas las apps abren, `winget upgrade --all` limpio, Windows Update intacto.

## W3 — Builder de ISO ✅ código · ⏳ aceptación en VM

Alcance acordado en [ADR-0011](decisions/0011-iso-builder-scope.md): ADK (`oscdimg`), actualizaciones del
Catálogo integradas, limpieza conservadora sin `/ResetBase`, solo VM por ahora.

1. `builder/New-GuildaIso.ps1` + `builder/stages/01-verify` … `10-iso`, cada etapa con `-WhatIf` y su propio log.
2. Manifiesto `builder/manifests/updates.json` (URL, KB, SHA-256) y comprobación de firma.
3. Inyección de `provisioning/` en `C:\ProgramData\GuildaOS`; el perfil se aplica con `FirstLogonCommands` (no `SetupComplete.cmd`, que Windows omite con clave OEM; addendum de ADR-0011); `autounattend.xml` del generador de W1.
4. Tests con DISM simulado; prueba real en la VM (BIOS/UEFI, Secure Boot, instalación desatendida, perfil aplicado).
5. Guía y lista de comprobación de instalación en PC físico (genérica hasta conocer el equipo).

Hecho: módulo `Guilda.Builder`, etapas 01–10, orquestador con `-WhatIf` y `-Resume`, tests con backends simulados,
guías [es](user/es/builder.md)/[en](user/en/builder.md), [nota de aprendizaje](learning/W3-builder.md) y
[registro de verificación](verification/2026-12-w3.md). Pendiente: primera construcción real y prueba en la VM.

## W4 — guilda-core + CLI ✅ código · ⏳ prueba con proveedores reales

Decisiones en [ADR-0012](decisions/0012-guilda-core.md): SDK oficial de cada proveedor, Claude Sonnet 5.5 por
defecto, claves con `keyring` (Administrador de credenciales), Claude + OpenAI + Mistral + OpenRouter + Ollama +
genérico compatible.

Hecho: proveedores, sesión con bucle de herramientas, políticas T0–T3 (T2/T3 rechazadas hasta W5), herramientas
T0 y `fs_write` T1 con deshacer, `core.toml` en capas, CLI `guilda`, tests con los SDK reales y transporte simulado,
guías [es](user/es/asistente.md)/[en](user/en/assistant.md), [nota](learning/W4-guilda-core.md) y
[verificación](verification/2026-12-w4.md). Pendiente: `guilda chat` con claves reales de cada proveedor y en la VM.
