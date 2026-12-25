# Herramientas del PC: seguridad, copias, apps, varios PCs, red e IA local

Novedades de W12 ([ADR-0023](../../decisions/0023-pc-tools.md)). Se suman a las de
[rendimiento](rendimiento.md) y funcionan igual: desde el comando `guilda`, desde el asistente o con
`provisioning/performance/Invoke-GuildaPerformance.ps1`. Añade `--json` para leer el resultado desde
otro programa.

> Pruébalo todo primero en la VM de pruebas ([vm-de-pruebas.md](vm-de-pruebas.md)).

## Auditoría de seguridad

```powershell
guilda security
```

Repasa el antivirus y la edad de sus firmas, la protección contra alteraciones, el firewall, BitLocker,
Arranque seguro, el TPM, la integridad de memoria, el UAC, SmartScreen, cuántos administradores hay y si
trabajas con uno, Escritorio remoto, SMB 1.0, la cuenta de invitado y la última actualización.

**No cambia nada.** Cada aviso dice cómo activar tú la protección que falta (por ejemplo
`start windowsdefender:`). Algunos datos (BitLocker, Arranque seguro, TPM) solo se ven en una terminal
de administrador; si no lo es, lo dice en vez de adivinar.

## Copias de seguridad

```powershell
guilda backup set E:\                          # una vez: el disco externo o una carpeta de red
guilda backup set \\nas\copias --folder MyDocuments --folder D:\Clientes
guilda backup run                              # copia ahora
guilda backup                                  # dónde, qué carpetas y de cuándo es la última buena
guilda backup restore Documents                # a %USERPROFILE%\GuildaRestore\<fecha>\Documents
guilda backup restore Documents --to C:\Users\ana\Documents   # añade solo lo que falta
```

- Por defecto copia Documentos, Escritorio, Imágenes, Vídeos y Música.
- Se guarda en `<destino>\GuildaBackup\<PC>\<usuario>\<carpeta>`.
- **Nunca borra nada en el destino.** Si borras un archivo por error (o lo cifra un ransomware), la copia
  anterior sigue ahí.
- Después de copiar lo comprueba. Cada carpeta acaba como `Verified`, `Unverified` (había archivos en uso),
  `Failed` o `Missing`. El registro está en `%LOCALAPPDATA%\GuildaOS\performance\backup-logs`.
- Restaurar **nunca sobrescribe** un archivo que ya existe.
- `guilda health` avisa si la última copia buena tiene más de 7 días.

Puedes pedir al asistente "haz una copia ahora": te enseña qué va a hacer y espera a que lo confirmes.

## Actualizar apps

```powershell
guilda apps setup                    # una vez: instala el módulo Microsoft.WinGet.Client para tu usuario
guilda apps                          # qué apps tienen versión nueva
guilda apps update Mozilla.Firefox   # una
guilda apps update --all             # todas menos las retenidas
guilda apps hold VideoLAN.VLC        # esta se queda en su versión
guilda apps release VideoLAN.VLC
```

Algunos instaladores piden permiso de administrador (UAC): por eso las actualizaciones las lanzas tú.

## Aviso semanal

```powershell
guilda schedule on      # lunes a las 10:00, con tu usuario, sin privilegios
guilda schedule         # estado y resultado del último aviso
guilda schedule off
guilda check --notify   # lo mismo, ahora
```

Si hay avisos de salud o de seguridad, o apps por actualizar, sale una notificación de Windows. **No
instala ni cambia nada**: era la idea inicial, pero una tarea en segundo plano no puede responder a una
ventana de UAC, y actualizar sin nadie delante es justo lo que GuildaOS evita.

## Informe de varios PCs

En cada PC (por ejemplo, con el aviso semanal o a mano):

```powershell
guilda report --out \\servidor\informes
```

En el tuyo:

```powershell
guilda fleet \\servidor\informes      # crea \\servidor\informes\fleet.html
```

La página tiene una tabla con antivirus, BitLocker, firewall, actualizaciones, copia y apps pendientes de
cada PC, y debajo el detalle. No lleva scripts y todo el texto se escapa, así que es segura aunque otros
puedan escribir en la carpeta. Los archivos que no son informes de GuildaOS se saltan y se listan.

## Red

```powershell
guilda net ping                         # router, 1.1.1.1 y 9.9.9.9
guilda net ping eu.servidor-juego.com --count 50
guilda net dns --provider quad9         # DNS cifrado (DoH); terminal de administrador
guilda net dns                          # estado
guilda net dns --provider reset         # vuelve a como estaba
```

- `ping` da latencia media, **jitter** (cuánto varía) y pérdida, y si vas por Wi-Fi o por cable. Para
  jugar, más de 30 ms de jitter o más del 1 % de pérdida se notan.
- `dns` usa los cmdlets de Windows. Activa "solo cifrado": si la consulta cifrada falla, Windows no vuelve
  en silencio al DNS sin cifrar. Guarda cómo estaba la red la primera vez, y `reset` lo devuelve todo.
- En un PC unido a un dominio de empresa se niega: el DNS lo decide la empresa.

## IA local según tu tarjeta gráfica

```powershell
guilda ai                               # qué modelos de Ollama caben en tu GPU (o en la RAM)
ollama pull llama3.1:8b
guilda ai use llama3.1:8b --default     # el asistente lo usa, sin clave de API
```

Con una tarjeta de 4 GB o más el modelo va en la GPU; si no, en el procesador con la mitad de la RAM, más
lento. Si hay muy poca memoria, te dirá que un proveedor en la nube irá mejor. `guilda ai use` escribe
`providers.ollama.model` (y con `--default` también `assistant.provider`) en tu `core.toml`.

## Panel del PC en la ventana de chat

El botón **PC** de la ventana de GuildaOS abre un panel con el informe de salud, las apps de inicio con
interruptores y el botón de sesión de juego. Usa las mismas herramientas; lo que apagues se deshace con
`guilda startup undo`. Las entradas de Seguridad de Windows no se pueden apagar.
