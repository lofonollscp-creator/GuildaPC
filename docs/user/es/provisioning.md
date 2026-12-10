# Aplicar la capa GuildaOS (perfil `base`, W1)

Requisitos: Windows 11 (Pro, Enterprise o Education) recién instalado, PowerShell 7
(`winget install Microsoft.PowerShell`) y una copia de este repositorio en el equipo.
**Pruébalo primero en la VM de pruebas** ([guía](vm-de-pruebas.md)).

## 1. Ver qué cambiaría (sin tocar nada)

```powershell
.\provisioning\Invoke-GuildaProvision.ps1 -Profile base -WhatIf
```

Muestra cada ajuste con su acción: `WouldChange`, `NoChange`, `Skipped` (no aplica a tu edición) o
`NotApplicable` (el componente no existe en esta compilación).

## 2. Aplicar (PowerShell 7 como administrador)

```powershell
.\provisioning\Invoke-GuildaProvision.ps1 -Profile base
```

Qué hace, en orden:

1. Valida el perfil (`provisioning/profiles/base.psd1`).
2. Crea un **punto de restauración**, si la Protección del sistema está activa. Windows solo permite
   uno cada 24 h; si no se puede crear, avisa y sigue, porque el diario también permite deshacer.
3. Aplica cada ajuste y **guarda el valor anterior** en
   `%ProgramData%\GuildaOS\provision\runs\<id>\journal.json`, junto con un `reg export` de las claves tocadas.
4. Comprueba que cada valor del registro ha quedado escrito.
5. Los ajustes de usuario se aplican **a tu cuenta y al perfil por defecto**, así que las cuentas
   nuevas también los reciben.

Cierra sesión o reinicia para que todo surta efecto. Si lo ejecutas otra vez, debe decir
*"Nothing to change"*: es idempotente.

## 3. Deshacer

```powershell
.\provisioning\Invoke-GuildaProvision.ps1 -ListRuns          # ver ejecuciones
.\provisioning\Invoke-GuildaProvision.ps1 -Undo              # deshacer la última
.\provisioning\Invoke-GuildaProvision.ps1 -Undo -RunId <id>  # deshacer una concreta
```

Las apps Appx eliminadas (Copilot, Noticias, Solitario…) **no se restauran solas**: el undo te lo
indica y puedes reinstalarlas desde Microsoft Store.

## Qué cambia el perfil `base`

| Área | Cambios |
|---|---|
| Idiomas | Instala los paquetes es-ES, ca-ES y en-US |
| Privacidad | Datos de diagnóstico mínimos (Pro: «Requeridos»; Enterprise/Education: «Seguridad»), sin ID de publicidad, sin experiencias personalizadas, sin sugerencias ni consejos, sin historial de actividad, búsqueda del Inicio sin Bing, sin Widgets |
| IA | Recall no disponible y sin capturas; política «Quitar la app Microsoft Copilot», Copilot oculto y desinstalado |
| Apps | Quita Noticias, El Tiempo, Bing Search, Solitario, Clipchamp, Teams personal, Centro de comentarios y la app de Microsoft 365. Se pueden reinstalar desde la Store |
| Explorador | Extensiones visibles, ruta completa en el título, se abre en «Este equipo» |
| Tema | Modo oscuro |
| Windows Update | Horas activas de 8:00 a 23:00; sin reinicio automático con la sesión abierta. **Windows Update sigue funcionando** |
| Branding | Fondo de escritorio, logo y fabricante en Configuración > Sistema > Información. La pantalla de bloqueo solo en Enterprise/Education: en Pro no hay método soportado sin MDM |

**Lo que nunca toca:** Defender, Firewall, UAC, SmartScreen, BitLocker, Arranque seguro, VBS/HVCI ni Windows Update.

## Instalación desatendida (opcional, VM)

```powershell
.\provisioning\unattend\New-GuildaUnattend.ps1 -UserName guilda -ImageName 'Windows 11 Enterprise Evaluation' -DiskMode WipeDisk0 -ConfirmWipeDisk0
```

Genera `out\autounattend.xml` en es-ES, con teclado español, zona horaria de Madrid y una cuenta
local de administrador. Pide la contraseña por teclado; el fichero la guarda en Base64, **que no es
cifrado**, así que bórralo después de instalar. Cópialo a la raíz de un USB o de una segunda ISO.

- `-DiskMode WipeDisk0` **borra el disco 0** sin preguntar: úsalo solo en VMs. Sin esa opción,
  el instalador te pregunta dónde instalar.
- El idioma `es-ES` necesita la ISO en español.
- Microsoft quitó los atajos para crear una cuenta local (`bypassnro`). Este fichero usa el método
  documentado (`LocalAccounts`), pero **hay que comprobar en la VM que sigue funcionando en 26H2**.
