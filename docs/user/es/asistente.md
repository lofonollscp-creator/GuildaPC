# El asistente de GuildaOS: `guilda` (W4)

`guilda` es el asistente de IA de GuildaOS en la terminal. Habla con **Claude** (por defecto,
Claude Sonnet 5.5), OpenAI, Mistral, OpenRouter, **Ollama** (modelos locales) o cualquier servidor
compatible con OpenAI (LM Studio, llama.cpp). Puede mirar tu sistema y escribir archivos de tu
carpeta de usuario, siempre con la posibilidad de deshacer.

## Instalación

Instala GuildaOS desde un paquete de versión ([guía](instalar-y-actualizar.md)): el componente `Runtime` deja `guilda` en el PATH.

### Desde el repositorio (desarrollo)

Python 3.12 o posterior (el perfil `dev` instala Python 3.14 y `uv`):

```powershell
python -m pip install -e src/guilda-core -e src/guilda-cli
```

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

[providers.gemini]            # clave de Google AI Studio: guilda key set gemini
model = "<elige uno de 'guilda models -p gemini'>"
```

### Proveedor de reserva (fallback)

Si el proveedor elegido falla **antes de mostrar nada** (sin red, sin clave, clave rechazada, modelo
inexistente, límite de uso o servidor caído), `guilda` puede seguir con el siguiente de una lista:

```toml
[assistant]
fallback = ["openai", "ollama"]   # en este orden; cada uno necesita su model
```

- Está **desactivado por defecto**: al cambiar de proveedor, la conversación se envía a otra empresa.
- Verás un aviso: `[anthropic failed (...); continuing with openai · gpt-...]`.
- Cada mensaje nuevo vuelve a intentarlo primero con tu proveedor preferido.
- Si un error llega con la respuesta ya a medias, o la petición es inválida (400), no se cambia.
- `guilda chat --no-fallback` lo desactiva para una sesión.

### Coste aproximado

Al salir de `guilda chat` verás los tokens y un coste aproximado, por ejemplo `~0.0123 USD`.

- `guilda prices` muestra la tabla de precios (dólares por millón de tokens).
- Solo trae precios de Claude, tomados de la documentación de Anthropic con su fecha. Ollama cuesta 0.
- Para cualquier otro modelo pon tú el precio de su web; si no, verás `cost unknown`, nunca una cifra
  inventada:

```toml
[pricing."nombre-del-modelo"]
input = 1.25        # USD por millón de tokens de entrada
output = 10
cache_read = 0.125  # opcional
cache_write = 1.5   # opcional

[cost]
currency = "EUR"
rate = 0.86         # euros por dólar; lo fijas tú, GuildaOS no consulta tipos de cambio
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
- Los **cambios de sistema (T2)** pasan por el servicio `GuildaPrivSvc`, piden tu aprobación dos
  veces y se deshacen con `guilda undo --system`. Las herramientas solo aparecen si el servicio está
  instalado. Ver [Cambios de sistema](cambios-de-sistema.md).
- Los **cambios críticos (T3) se rechazan siempre**: hazlos tú a mano.

## Privacidad y coste

Lo que escribes y lo que el asistente lee para responderte se envía al proveedor elegido. Con Ollama
o un servidor local no sale nada del equipo. Con el proveedor de reserva activado,
un fallo puede enviar la conversación a otro proveedor de tu lista. Al salir de `guilda chat` se
muestran los tokens usados y el coste aproximado; lo que cuenta es la factura de cada proveedor.
