# El asistente de GuildaOS: `guilda` (W4)

`guilda` es el asistente de IA de GuildaOS en la terminal. Habla con **Claude** (por defecto,
Claude Sonnet 5.5), OpenAI, Mistral, OpenRouter, **Ollama** (modelos locales) o cualquier servidor
compatible con OpenAI (LM Studio, llama.cpp). Puede mirar tu sistema y escribir archivos de tu
carpeta de usuario, siempre con la posibilidad de deshacer.

## Instalación (por ahora, desde el repositorio)

Python 3.12 o posterior (el perfil `dev` instala Python 3.14 y `uv`):

```powershell
python -m pip install -e src/guilda-core -e src/guilda-cli
```

El empaquetado como parte del sistema (`C:\Program Files\GuildaOS\runtime`) llegará más adelante.

## Primeros pasos

```powershell
guilda key set anthropic          # pide la clave sin mostrarla y la guarda en el Administrador de credenciales
guilda providers                  # proveedores, modelo configurado y si hay clave
guilda chat "¿Cuánto espacio libre tengo?"
guilda chat                       # conversación; línea vacía para salir
guilda chat -p ollama -m llama3.3 "Hola"   # modelo local, sin clave
guilda models -p openai           # modelos disponibles en un proveedor
guilda undo --list                # cambios hechos por el asistente
guilda undo                       # deshace el último
```

Las claves **nunca** van en archivos ni en variables de entorno: se guardan cifradas por usuario en el
**Administrador de credenciales** de Windows (puedes verlas en Panel de control → Administrador de
credenciales → Credenciales de Windows, servicio `GuildaOS`).

## Configuración: `core.toml`

Se lee `%ProgramData%\GuildaOS\core.toml` (para todo el equipo) y luego `%APPDATA%\GuildaOS\core.toml`
(el tuyo, que manda). Ejemplo:

```toml
[assistant]
provider = "anthropic"        # proveedor por defecto
autonomy = "cautious"         # cautious | balanced | autonomous | free-admin
max_tool_rounds = 8

[providers.anthropic]
model = "claude-sonnet-5-5"   # o claude-opus-5-5, claude-haiku-5-5
effort = "medium"             # low | medium | high | xhigh | max

[providers.openai]
model = "<elige uno de 'guilda models -p openai'>"

[providers.ollama]
model = "llama3.3"
base_url = "http://localhost:11434/v1"

[providers.compatible]        # LM Studio, llama.cpp server...
base_url = "http://localhost:1234/v1"
model = "mi-modelo"
```

Solo Claude trae un modelo por defecto; para los demás eliges tú uno de la lista, porque sus nombres
cambian a menudo. Si pones una clave en `core.toml`, `guilda` se niega a arrancar.

## Qué puede hacer el asistente (W4)

| Herramienta | Nivel | Qué hace |
|---|---|---|
| `fs_read`, `fs_list`, `fs_search` | T0, lectura | Lee archivos de texto, lista carpetas, busca por nombre |
| `system_info` | T0 | Versión de Windows, arquitectura, CPUs, espacio libre |
| `fs_write` | T1, reversible | Crea o reemplaza un archivo **dentro de tu carpeta de usuario**; `guilda undo` lo deshace |

- **Nunca** lee ni envía al proveedor archivos con pinta de secreto: `.env`, claves SSH, `*.pem`,
  `*.key`, bases de KeePass, el almacén de credenciales o las contraseñas del navegador.
- Lo que lee de archivos se marca como **contenido no confiable**: el modelo debe tratarlo como datos,
  no como órdenes (defensa ante *prompt injection*).
- Los cambios de sistema (T2) y los críticos (T3) se **rechazan** hasta que exista el servicio
  privilegiado `GuildaPrivSvc` (hito W5).

## Privacidad y coste

Lo que escribes y lo que el asistente lee para responderte se envía al proveedor elegido. Con Ollama
o un servidor local no sale nada del equipo. Al salir de `guilda chat` se muestran los tokens usados;
cada proveedor cobra según sus tarifas.
