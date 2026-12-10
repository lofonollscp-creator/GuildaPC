# Claude Code en GuildaOS (W7)

[Claude Code](https://code.claude.com/docs) puede cuidar de tu PC a través de **guilda-mcp**: las mismas
herramientas, reglas y deshacer que el asistente de GuildaOS. GuildaOS también da a Claude Code unas
reglas (un `CLAUDE.md` de sistema) y cinco skills para tareas habituales.

> Pruébalo primero en la VM de pruebas ([guía](vm-de-pruebas.md)).

## Qué recibe Claude Code

| Herramienta (`mcp__guilda__...`) | Qué hace | ¿Te pregunta? |
|---|---|---|
| `fs_read`, `fs_list`, `fs_search`, `system_info` | Leer archivos y carpetas, información del sistema | Claude Code pregunta, salvo que lo hayas permitido |
| `fs_write` | Crear o reemplazar un archivo de texto en tu perfil | Claude Code pregunta; `guilda undo` lo deshace |
| `system_service`, `system_policy`, `system_package` | Servicios, directivas de equipo, aplicaciones (solo si GuildaPrivSvc está instalado) | Claude Code pregunta, **y además** GuildaPrivSvc muestra su propia ventana con el cambio exacto |
| `system_changes` | Ver los últimos cambios de sistema | Claude Code pregunta, salvo que lo hayas permitido |

Los cambios que GuildaOS nunca automatiza (Defender, firewall, arranque, discos, cuentas...) ni siquiera
se ofrecen. Ver [cambios de sistema](cambios-de-sistema.md).

Skills: `guilda-packages`, `guilda-policies`, `guilda-services`, `guilda-undo`, `guilda-rebuild-iso`.
Claude Code las usa solo cuando tu petición encaja, o puedes llamar a una con `/guilda-packages`.

## Configurarlo

1. Instala Claude Code: viene en el perfil `dev` ([software](software.md)), o
   `winget install Anthropic.ClaudeCode`. Ejecuta `claude` una vez e inicia sesión. Necesitas un plan
   Claude Pro, Max, Team o Enterprise, o una cuenta de Anthropic Console. GuildaOS no guarda ninguna
   cuenta ni clave.
2. Instala guilda-mcp en el mismo entorno de Python que el asistente:

   ```powershell
   pip install -e src/guilda-mcp
   ```

3. Instala las reglas y las skills para todos los usuarios, desde un PowerShell 7 **elevado**:

   ```powershell
   .\provisioning\claude\Install-GuildaClaudeCode.ps1 -Scope System -WhatIf
   .\provisioning\claude\Install-GuildaClaudeCode.ps1 -Scope System
   ```

   Van a `C:\Program Files\ClaudeCode`, que solo los administradores pueden cambiar. Si esa carpeta ya
   tiene un `CLAUDE.md` de tu organización, el script se detiene y no lo toca.

4. Registra guilda-mcp para ti, desde un PowerShell normal (no elevado):

   ```powershell
   .\provisioning\claude\Install-GuildaClaudeCode.ps1 -Scope User
   ```

5. En Claude Code, `/mcp` muestra `guilda` y sus herramientas, y al escribir `/guilda` aparecen las skills.

Para quitarlo todo, ejecuta los mismos comandos con `-Uninstall`.

## Permitir herramientas

Claude Code pregunta antes de cada llamada. Para que no pregunte por las de solo lectura, añádelas a tu
lista de permitidas en `%USERPROFILE%\.claude\settings.json`:

```json
{ "permissions": { "allow": ["mcp__guilda__fs_read", "mcp__guilda__fs_list", "mcp__guilda__fs_search", "mcp__guilda__system_info", "mcp__guilda__system_changes"] } }
```

Piénsalo dos veces antes de permitir para siempre `fs_write` o las herramientas `system_*`. Los cambios de
sistema siguen mostrando la ventana de GuildaPrivSvc cada vez.

## Conviene saber

- `guilda-mcp --list` muestra las herramientas que verá Claude Code.
- Los cambios de sistema de Claude Code aparecen en `guilda undo --list --system` como cualquier otro, y el
  registro de auditoría de GuildaPrivSvc los anota con el origen `guilda-mcp`.
- El `CLAUDE.md` de sistema guía a Claude Code, pero no es un candado: Claude Code puede seguir ejecutando
  comandos como tú, después de preguntar. Lee lo que propone.
- Claude Desktop y otros clientes MCP también pueden usar guilda-mcp: registra `guilda-mcp` como servidor stdio.
