# Cambios de sistema con el asistente (W5)

El asistente `guilda` funciona con tu usuario, sin permisos de administrador. Para cambiar algo del
equipo, se lo pide a **GuildaPrivSvc**, un servicio de Windows de GuildaOS que:

- solo hace unos pocos tipos de cambio, que conoce;
- se niega siempre a tocar las protecciones de Windows;
- te pide confirmación en una ventana propia;
- guarda cada cambio en un diario para que puedas deshacerlo.

> Pruébalo primero en la máquina virtual de pruebas ([guía](vm-de-pruebas.md)).

## Qué puede cambiar

| Herramienta | Qué hace | Se deshace con |
|---|---|---|
| `system_service` | Arrancar o parar un servicio, o cambiar cómo arranca (automático, retrasado, manual, deshabilitado) | El estado anterior del servicio |
| `system_policy` | Poner o quitar una directiva de equipo bajo `HKLM\SOFTWARE\Policies` (navegadores, Office...) | El valor anterior. Si la clave no existía, se borra |
| `system_package` | Instalar (para todos los usuarios) o desinstalar un programa con winget, por su id exacto | Desinstalar, o reinstalar la versión que había |
| `system_changes` | Ver los últimos cambios y su estado | — |

## Qué no hará nunca

- Parar o reconfigurar Defender, el firewall, Windows Update, BitLocker, la activación ni los
  servicios básicos de Windows. Sí puede **arrancarlos** si están parados.
- Cambiar directivas de Defender, firewall, actualizaciones, SmartScreen, AppLocker, instalador de
  Windows, escritorio remoto, certificados raíz, PowerShell o registro de eventos.
- Desinstalar App Installer, WebView2, Edge, PowerShell, Terminal, el runtime de VC++ o .NET 10.
- Tocar controladores, arranque, discos, cuentas o contraseñas. Los cambios T3 (críticos) no se
  automatizan nunca: hazlos tú a mano.

## Cómo es un cambio

1. Le pides algo al asistente, por ejemplo: «pon example.org como página de inicio de Chrome».
2. El asistente pide al servicio el **plan**: qué hay ahora, qué habrá después, cómo se deshace y si
   habrá punto de restauración. El chat te muestra ese plan y pregunta `Allow? [y/N]`.
3. Si dices que sí, **Windows abre una ventana del servicio** con el mismo cambio. El botón por defecto
   es **No**. Si no contestas en 2 minutos, cuenta como no.
4. El primer cambio de cada día crea antes un **punto de restauración**.
5. El servicio hace el cambio y comprueba que se ha aplicado. Después lo anota en el diario y en el
   registro de auditoría.

Si algo cambió entre el plan y tu aprobación, el servicio no aplica nada y lo dice (`conflict`).

## Deshacer

```powershell
guilda undo --system --list             # cambios de sistema y su estado
guilda undo --system                    # deshace el último que sigue aplicado
guilda undo --system 20261210-090000-00001-abcdef
```

Deshacer también pide confirmación en la ventana del servicio. Solo deshace si el sistema sigue
exactamente como lo dejó el cambio. Si algo o alguien lo ha cambiado después, no lo pisa.

Reinstalar una versión anterior de un programa solo funciona mientras esa versión siga en winget.

## Puntos de restauración: límites

- Windows crea como mucho **uno cada 24 horas** (si ya hay uno de hoy, no crea otro).
- Un punto de restauración **no devuelve tus archivos personales** a como estaban. Sirve para
  programas, controladores y configuración del sistema.
- Si «Protección del sistema» está desactivada en C:, el cambio se hace igualmente y la auditoría
  anota que no hubo punto.

Por eso el mecanismo principal es el **deshacer exacto** de cada cambio.

## Instalar el servicio (administrador, en la VM)

```powershell
dotnet publish src/guilda-privsvc/src/Guilda.PrivSvc -c Release -r win-x64 --self-contained false -o out/privsvc
.\provisioning\privsvc\Install-GuildaPrivSvc.ps1 -SourcePath out\privsvc -Member $env:USERNAME -WhatIf
.\provisioning\privsvc\Install-GuildaPrivSvc.ps1 -SourcePath out\privsvc -Member $env:USERNAME
```

Necesitas .NET 10 Runtime y PowerShell 7 para todos los usuarios (el perfil base los instala). El
instalador:

- crea el grupo `GuildaUsers` y te añade a él (cierra sesión y vuelve a entrar);
- instala el módulo `Microsoft.WinGet.Client` para todos los usuarios;
- copia el servicio a `C:\Program Files\GuildaOS\privsvc`;
- crea `C:\ProgramData\GuildaOS\privsvc`, donde están el diario y la auditoría y donde solo escribe
  SYSTEM;
- registra el servicio con privilegios reducidos.

Para quitarlo: `-Uninstall`. Añade `-RemoveData` para borrar también el diario y `-RemoveGroup` para
borrar el grupo.

## Comprobar la auditoría

```powershell
& "C:\Program Files\GuildaOS\privsvc\GuildaPrivSvc.exe" --verify-audit
```

Cada línea del registro lleva el hash de la anterior. Si alguien edita, borra o reordena líneas, el
comando dice en qué línea se rompe la cadena.
