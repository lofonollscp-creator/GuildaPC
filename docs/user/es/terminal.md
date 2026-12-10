# El asistente en el terminal: Ctrl+G (W6)

El módulo de PowerShell **GuildaAI** lleva el asistente a la línea de comandos:

- Escribe lo que quieres con tus palabras y pulsa **Ctrl+G**. La línea se sustituye por **un comando de PowerShell**. **No se ejecuta**: léelo, cámbialo si quieres, y pulsa Intro solo si es lo que quieres.
- En una **línea vacía**, **Ctrl+G** explica el último error y cómo arreglarlo.

Si no hay un comando seguro para lo que pides, la respuesta es una línea que empieza por `#` y explica por qué. Tu línea se queda como estaba.

## Instalación

El paquete de versión instala el módulo para todos los usuarios (componente `Terminal`, [guía](instalar-y-actualizar.md)); después añade `Enable-GuildaKeyHandler` a tu `$PROFILE`.

### Desde el repositorio (desarrollo)

Necesitas PowerShell 7.4 o posterior y el comando `guilda` (consulta [la guía del asistente](asistente.md)).

```powershell
Import-Module ./src/guilda-pwsh/GuildaAI/GuildaAI.psd1
Enable-GuildaKeyHandler
```

Para tenerlo en todas las sesiones, añade las dos líneas a tu `$PROFILE`. También puedes copiar la carpeta `GuildaAI` a `~\Documents\PowerShell\Modules`; entonces basta con `Import-Module GuildaAI`.

## Un perfil de Windows Terminal

```powershell
Install-GuildaTerminalProfile -IconPath provisioning/branding/generated/guilda.ico
```

Esto añade a Windows Terminal un perfil **GuildaOS**, que abre PowerShell con Ctrl+G ya activo. Es un "fragmento" (un archivo en `%LOCALAPPDATA%\Microsoft\Windows Terminal\Fragments\GuildaOS`); la configuración de Terminal no se toca. Reinicia Terminal para verlo. `Uninstall-GuildaTerminalProfile` lo quita.

## Sin la tecla

```powershell
Get-GuildaCommandSuggestion 'busca archivos de más de 1 GB en mi carpeta Descargas'
Get-GuildaErrorExplanation
guilda suggest "lista los servicios detenidos"
```

## Conviene saber

- El asistente solo **sugiere** el comando: en este modo no tiene herramientas y no puede ejecutar nada.
- Lo que escribes, la carpeta actual y, para las explicaciones, el último mensaje de error se envían al proveedor configurado. No lo uses en líneas que contengan contraseñas.
