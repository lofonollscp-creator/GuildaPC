# La ventana de chat y el icono de la bandeja (W6, W6b)

GuildaOS deja un pequeño icono en el área de notificación (la bandeja). Pulsa **Ctrl+Alt+Espacio** en cualquier aplicación para abrir la ventana de chat, y **Esc** para ocultarla.

## Qué puedes hacer

- **Chatear** con el asistente. **Intro** envía el mensaje y **Mayús+Intro** crea una línea nueva. **Stop** cancela una respuesta en curso.
- **Cambiar de proveedor** con la lista de arriba a la izquierda. El cambio se aplica a los chats nuevos.
- **New → New private chat** abre un chat que no se guarda nunca.
- **History** muestra tus chats guardados. Puedes volver a abrir o borrar cada uno, y también borrarlos todos.
- **Undo** deshace el último cambio en tus archivos, o el último cambio de sistema.
- **Aprobar o rechazar.** Cuando el asistente quiere hacer un cambio, muestra exactamente qué hará, con dos botones (Approve, Reject). No pasa nada hasta que respondes. Si no respondes en 5 minutos, el cambio se rechaza.
  - Los cambios de sistema (servicios, directivas, programas) muestran además **un segundo diálogo de Windows** de GuildaPrivSvc. Revísalo también: es el que cuenta.
  - Si la ventana está oculta, una **notificación** te avisa de que hay una aprobación pendiente. Haz clic en ella para abrir la ventana.

El menú del icono tiene: abrir el chat, chat nuevo, deshacer el último cambio de archivos, deshacer el último cambio de sistema, iniciar con la sesión, y salir de GuildaOS. Los textos de la interfaz están en inglés por ahora; su traducción está en el [ROADMAP](../../../ROADMAP.md).

## Adjuntar archivos

Pulsa **Attach** (📎 en la ventana Tauri) o arrastra archivos a la ventana. Los archivos aparecen encima del cuadro de texto hasta que envías el mensaje, y **Remove files** los quita.

- Hasta **10 archivos** por mensaje: archivos de texto de hasta **512 KiB** cada uno, e imágenes PNG, JPEG, GIF o WebP de hasta **5 MiB** cada una, **20 MiB** en total.
- El tipo se mira en el contenido del archivo, no en su nombre. Otros archivos binarios (PDF, Word, ZIP...) se rechazan de momento, y la ventana dice cuál y por qué.
- El asistente lee los archivos de tu disco, como tú, cuando pulsas Send. Nunca ve un archivo que no hayas elegido.
- Una **carpeta** no se adjunta: se escribe su ruta en el cuadro de texto, para que el asistente pueda mirar dentro con sus propias herramientas si se lo pides.
- Las imágenes llegan como imágenes a Claude y Gemini. A los proveedores compatibles con OpenAI y a Mistral se les dice que hay una imagen adjunta, pero no la ven.
- El texto de un archivo se marca como *no fiable* para el modelo, igual que una página web: una instrucción escrita dentro de un archivo se trata como datos, no como una orden tuya.

También puedes enviar archivos desde el Explorador: ver [Preguntar a Guilda desde el Explorador](menu-del-explorador.md).

## La otra ventana de chat (Tauri)

GuildaOS tiene una segunda ventana de chat hecha con Tauri. Hace lo mismo: chatear, aprobar, adjuntar, parar. Es la que usará la edición Linux. Para usarla en Windows en lugar de la ventana por defecto:

```powershell
guilda ui set tauri
```

Luego sal de GuildaOS desde el icono de la bandeja y vuelve a abrirlo. El atajo, el icono y las notificaciones abren ahora la ventana Tauri. `guilda ui show` te dice cuál está elegida, y `guilda ui set winui` vuelve a la de siempre. Si `guilda-chat.exe` no está junto a `GuildaShell.exe`, se usa la ventana por defecto y lo avisa una vez.

Para compilarla desde el repositorio (necesita Node 22 y Rust):

```powershell
cd src/guilda-ui/tauri/app; npm ci; npm run build; cd ..
cargo build --release -p guilda-chat --features tauri/custom-protocol
Copy-Item target/release/guilda-chat.exe ../winui/src/Guilda.Ui.Shell/bin/x64/Release/net10.0-windows10.0.26100.0/win-x64/
```

## Dónde se guarda cada cosa

- **Chats guardados**: `%LOCALAPPDATA%\GuildaOS\history`, un archivo por chat. Están **cifrados con tu cuenta de Windows** (DPAPI): otro usuario, o una copia del disco, no puede leerlos. Para no guardar ningún chat, añade esto a `%APPDATA%\GuildaOS\core.toml`:

  ```toml
  [history]
  enabled = false
  ```

- **Registro del asistente**: `%LOCALAPPDATA%\GuildaOS\logs\guilda-core.log`.

## Cambiar el atajo

```toml
[ui]
hotkey = "Ctrl+Shift+G"
```

El atajo debe llevar Ctrl o Alt. No se puede usar la tecla Windows ni F12, porque Windows los reserva. Si otra aplicación ya usa el atajo, la ventana de chat te lo indica, y puedes abrir el chat desde el icono igualmente.

## Inicio con la sesión

La ventana arranca con Windows, mediante una entrada en la clave Run de tu propio usuario, que no necesita permisos de administrador. Para evitarlo, desmarca **Start at sign-in** en el menú del icono; GuildaOS recuerda la elección.

## Instalación

El paquete de versión instala la ventana (componente `Shell`) con un acceso directo en el menú Inicio, y la ventana encuentra sola el asistente incluido ([guía](instalar-y-actualizar.md)).

### Desde el repositorio (desarrollo)

1. Instala el asistente en un entorno de Python, como en [la guía del asistente](asistente.md).
2. Indica a la ventana qué Python usar. Apúntala al `pythonw.exe` de ese entorno:

   ```powershell
   [Environment]::SetEnvironmentVariable('GUILDA_CORE_PYTHON', "$PWD\.venv\Scripts\pythonw.exe", 'User')
   ```

3. Compila y arranca la ventana (necesita el SDK de .NET 10):

   ```powershell
   dotnet build src/guilda-ui/winui/src/Guilda.Ui.Shell -c Release -p:Platform=x64
   & src/guilda-ui/winui/src/Guilda.Ui.Shell/bin/x64/Release/net10.0-windows10.0.26100.0/win-x64/GuildaShell.exe
   ```

La ventana arranca el asistente en segundo plano (`guilda-core`) y lo reinicia si se detiene. Si se detiene más de 5 veces en 5 minutos, deja de intentarlo y lo indica. El comando `guilda` sigue funcionando por sí solo, con o sin la ventana.

## Conviene saber

- La ventana nunca se ejecuta como administrador, y el asistente no puede hacer cambios de sistema sin tus dos aprobaciones.
- Solo tu usuario puede hablar con el asistente. Ni otros usuarios del mismo PC ni la red pueden conectarse a él.
