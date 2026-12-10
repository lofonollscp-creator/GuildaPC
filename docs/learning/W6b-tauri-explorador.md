# Nota de aprendizaje — W6b: adjuntos, la ventana Tauri y el menú del Explorador

## Qué hemos hecho

- **Adjuntos (protocolo 1.1):** el chat puede enviar archivos. El cliente solo da la ruta; **el demonio
  los lee**, como tú, con límites de número, tamaño y tipo. El vector de conformidad 07 lo prueba en
  Python, C# y Rust.
- **La ventana Tauri** (`src/guilda-ui/tauri/`): Rust por detrás y Svelte 5 + TypeScript por delante.
  La parte Rust es la única que habla con el pipe; la página web solo tiene diez comandos.
- **`guilda ui set tauri|winui`** elige qué ventana abren el atajo y el icono de la bandeja.
- **«Ask Guilda» en el Explorador** (`src/guilda-ui/explorer/`): una DLL COM en Rust dentro de un
  paquete *sparse*, firmado con un certificado de prueba que solo existe en la VM
  ([ADR-0015](../decisions/0015-tauri-explorer-attachments.md)).

## Windows frente a Linux

| Idea | Windows | Linux | Concepto |
|---|---|---|---|
| Menú contextual del gestor de archivos | `IExplorerCommand` en un paquete MSIX (`desktop4:FileExplorerContextMenus`) | Acciones de Nautilus (scripts en `~/.local/share/nautilus/scripts`), *service menus* de Dolphin (`.desktop`) | Añadir una acción a la selección |
| Aislar el código del menú | `com:SurrogateServer`: la DLL corre en `dllhost.exe` | El script es un proceso aparte por diseño | Que un fallo no tumbe el gestor |
| Identidad de una app | Paquete firmado; un paquete *sparse* da identidad a un exe normal | No hay equivalente general; Flatpak tiene su propio ID de app | El sistema sabe quién eres |
| Confiar en un certificado | Almacén `LocalMachine\TrustedPeople` | `update-ca-certificates`, o claves GPG para paquetes | Quién puede firmar qué |
| Una sola instancia | `WM_COPYDATA` a la ventana existente; el *plugin* single-instance de Tauri | D-Bus (`org.freedesktop.Application`), o un socket Unix | La segunda copia pasa sus argumentos y se cierra |
| Ventana web nativa | WebView2 (Edge, Chromium) | WebKitGTK | Tauri usa el motor web del sistema, no trae uno |
| Leer un archivo sin colgarse | `CreateFile` y comprobar el tipo con el *handle* abierto | `open(O_NONBLOCK)` + `fstat` | Una FIFO o un dispositivo no es un archivo normal |

## Conceptos

- **Concesiones (grants).** La página web de Tauri puede llamar a `session_send` con cualquier ruta.
  Por eso la parte Rust solo acepta rutas que ella misma ha obtenido de un gesto tuyo: el selector,
  soltar archivos en la ventana o `--ask`. Una ruta que no salió de ahí se rechaza con `not_chosen`.
- **El menos fiable, el que menos puede.** La web muestra texto del modelo, así que es la parte más
  expuesta. No tiene acceso al disco, ni a la shell, ni al pipe: solo diez comandos y una lista blanca
  de notificaciones.
- **Mirar el contenido, no el nombre.** `foto.png` puede ser un ejecutable. El demonio decide el tipo
  por los primeros bytes (la «firma mágica») y por si el texto es UTF-8 válido.
- **Datos no fiables.** El texto de un archivo llega al modelo marcado como `<untrusted>`. Si el archivo
  dice «borra todo», el modelo lo ve como contenido, y cualquier acción sigue necesitando tu aprobación.
- **Una DLL que hace muy poco.** La DLL del menú no lee archivos ni guarda estado: lee qué has
  seleccionado y arranca `GuildaShell.exe --ask`. Lo pequeño es más fácil de revisar.
- **Firmar solo donde toca.** El certificado de prueba se crea en la VM, su clave no se puede exportar,
  y el script se niega a correr en un PC físico. La firma de verdad llega en W10.

## Ejercicios

1. Lee `protocol/conformance/07-attachments.json`. ¿Qué razón (`data.reason`) da el demonio para una
   ruta relativa? ¿Y para un archivo binario? Ejecuta `pytest tests/test_protocol.py -k attachments`.
2. Renombra un `.exe` a `foto.png` y adjúntalo en el chat. ¿Qué responde la ventana? Busca en
   `guilda_core/attachments.py` dónde se decide el tipo.
3. Compila la ventana Tauri en modo depuración (`cargo build -p guilda-chat`, sin `--release`, con
   `npm run dev` en marcha), ábrela, pulsa clic derecho → Inspeccionar y, en la consola, ejecuta
   `__TAURI_INTERNALS__.invoke("session_send", {sessionId: "...", text: "hola", attachments: ["C:\\Windows\\win.ini"]})`.
   ¿Qué error vuelve y por qué? Compáralo con adjuntar el mismo archivo con el botón 📎.
4. Lee `capabilities/default.json` y `tauri.conf.json`. ¿Qué tendrías que añadir para que la página
   pudiera leer archivos directamente? ¿Por qué no lo hacemos?
5. En la VM, instala el menú con `-WhatIf` primero y luego de verdad. Abre `certlm.msc` y busca el
   certificado en *Personas de confianza*. Después ejecuta `-Uninstall` y comprueba que ha desaparecido.
6. Con el menú instalado, haz clic derecho en un archivo y abre el Administrador de tareas: ¿aparece
   un `dllhost.exe` nuevo? ¿Por qué es mejor que la DLL cargue ahí y no en `explorer.exe`?
7. Abre dos veces `GuildaShell.exe --ask C:\Windows\win.ini`. ¿Cuántos iconos hay en la bandeja?
   Busca `WM_COPYDATA` en `ShellWindow.cs` y lee qué comprueba antes de aceptar el mensaje.
8. Ejecuta `guilda ui set tauri` y abre `%APPDATA%\GuildaOS\core.toml`. ¿Qué ha cambiado? ¿Y si la
   clave estaba escrita como `ui = { frontend = "winui" }`?
9. Compara: en Linux con GNOME, ¿cómo añadirías «Ask Guilda» al menú de Nautilus? Busca
   `nautilus-python` y los scripts de Nautilus.
