# Nota de aprendizaje — W6: la interfaz

## Qué hemos hecho

- **`guilda-core` como demonio** (`guilda_core.server`): JSON-RPC 2.0 sobre un *named pipe* por
  usuario, con historial cifrado con DPAPI.
- **El protocolo v1** (`src/guilda-core/protocol/`): un esquema JSON y vectores de conformidad, que
  pasan tanto el servidor Python como el cliente C#.
- **El shell WinUI 3** (`src/guilda-ui/winui/`): icono en la bandeja, Ctrl+Alt+Espacio, chat,
  aprobar/rechazar/deshacer y notificaciones.
- **El terminal:** `guilda suggest` y el módulo **GuildaAI** (Ctrl+G, perfil de Windows Terminal)
  ([ADR-0014](../decisions/0014-ui-shell-and-protocol.md)).

## Windows frente a Linux

| Idea | Windows | Linux | Concepto |
|---|---|---|---|
| Canal local por usuario | *Named pipe* `\\.\pipe\guilda-core-<SID>` con DACL solo para tu SID | Socket Unix en `$XDG_RUNTIME_DIR` (modo 0700) | Solo tu usuario puede conectar |
| Que nadie ocupe el nombre antes | `FILE_FLAG_FIRST_PIPE_INSTANCE` | Directorio privado; `bind` falla si ya existe | Evitar el *squatting* |
| Cifrar datos del usuario | DPAPI (`CryptProtectData`), ligado a tu inicio de sesión | `libsecret` / llavero de GNOME, o `age` con una clave en el llavero | Sin claves que gestionar a mano |
| Arrancar con la sesión | Clave `HKCU\...\Run` | `~/.config/autostart/*.desktop` o `systemd --user` | Arranque por usuario, sin administrador |
| Icono en la bandeja | `Shell_NotifyIcon` | StatusNotifierItem (D-Bus) | Un proceso pequeño siempre visible |
| Atajo global | `RegisterHotKey` | Depende del escritorio (GNOME, KDE); en Wayland, el portal GlobalShortcuts | El sistema reparte las teclas |
| Notificaciones | `AppNotificationManager` (Windows App SDK) | `org.freedesktop.Notifications` (D-Bus) | Avisar sin robar el foco |
| Atajos de la shell | PSReadLine (`Set-PSReadLineKeyHandler`) | `bind -x` en bash, widgets de zle en zsh | Editar la línea antes de ejecutarla |
| Perfiles del terminal | Fragmentos JSON de Windows Terminal | Perfiles de GNOME Terminal (dconf) | Añadir sin tocar la configuración del usuario |

## Conceptos

- **Un cerebro, varias caras.** Toda la lógica vive en `guilda-core`. Las interfaces solo dibujan y
  envían. Así WinUI hoy y Tauri mañana se comportan igual.
- **Vectores de conformidad.** Una conversación escrita en JSON: qué envía el cliente y qué debe
  contestar el servidor. El mismo archivo prueba el servidor (Python) y el cliente (C#), así que
  ninguno de los dos puede desviarse del protocolo sin que falle un test.
- **NDJSON.** Un objeto JSON por línea. Es fácil de leer con cualquier herramienta, y el límite de
  1 MiB por línea evita que un mensaje enorme agote la memoria.
- **Aprobación de ida y vuelta.** El demonio pregunta (`approval.requested`) y espera la respuesta.
  Si el cliente se va, todo lo pendiente se rechaza: nunca se aprueba por omisión.
- **Confiar en el servidor, no solo en el nombre.** El shell comprueba que el proceso que sirve el pipe
  es el que él arrancó y que pertenece a su usuario.
- **Sugerir, no ejecutar.** Ctrl+G pone el comando en la línea, pero el Intro lo pulsas tú.

## Ejercicios

1. Arranca el demonio a mano con `python -m guilda_core.server --stdio` y escribe:
   `{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocol":1,"client":{"name":"yo","version":"0"}}}`.
   ¿Qué métodos y proveedores anuncia la respuesta?
2. Lee `protocol/conformance/03-approval-approved.json` y sigue la conversación paso a paso. Después
   cambia el primer `"approved": true` por `false` y ejecuta `pytest tests/test_protocol.py`. ¿Qué paso
   falla y por qué? Compáralo con `04-approval-rejected.json`.
3. Con el shell en marcha, mira la DACL del pipe con `accesschk -p guilda-core` (Sysinternals).
   ¿Aparece algún SID aparte del tuyo?
4. Abre `%LOCALAPPDATA%\GuildaOS\history` y abre un archivo `.dpapi` con el Bloc de notas. Después
   inicia sesión con otro usuario e intenta descifrarlo con
   `[Security.Cryptography.ProtectedData]::Unprotect(...)`. ¿Qué pasa?
5. Mata `pythonw.exe` desde el Administrador de tareas cinco veces seguidas. ¿Qué dice el icono de la
   bandeja? Lee `RestartPolicy` en `CoreProcess.cs`.
6. Cambia `ui.hotkey` a `Win+G` en `core.toml`. ¿Qué responde `guilda`? ¿Y el shell? ¿Por qué Windows
   se reserva esas combinaciones?
7. En PowerShell con GuildaAI, escribe «cuánto ocupa mi carpeta Descargas» y pulsa Ctrl+G. Antes de
   pulsar Intro, lee el comando: ¿qué haría `-Recurse`? Después provoca un error (`Get-Item noexiste`)
   y pulsa Ctrl+G con la línea vacía.
8. Calcula a mano el GUID del perfil de Windows Terminal con Python (`uuid.uuid5`, nombres en UTF-16LE)
   y compáralo con `(Get-GuildaTerminalFragment).profiles[0].guid`.
9. Compara: ¿cómo harías un atajo global en Linux con Wayland? Busca el portal
   `org.freedesktop.portal.GlobalShortcuts`.
