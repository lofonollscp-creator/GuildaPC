# Rendimiento, empresa y gaming (W11)

> Más herramientas (seguridad, copias, apps, varios PCs, red, IA local): [herramientas-del-pc.md](herramientas-del-pc.md).

Herramientas para que el PC vaya ágil sin trucos peligrosos. Todo lo que cambia algo se puede deshacer,
y nada toca Defender, el firewall, Windows Update, VBS/Integridad de memoria, el arranque seguro ni los
servicios de Windows. Las decisiones están en [ADR-0022](../../decisions/0022-performance-and-roles.md).

**Pruébalo antes en la VM** ([guía](vm-de-pruebas.md)).

Cada herramienta se usa de tres formas:

- con la CLI `guilda` (si instalaste GuildaOS);
- pidiéndoselo al asistente ("¿por qué va lento mi PC?", "quita Spotify del inicio");
- con el script, desde el repositorio:
  `.\provisioning\performance\Invoke-GuildaPerformance.ps1 <comando>`.

`--json` (o `-Json` en el script) da la salida en JSON.

## Informe de salud: `guilda health`

```powershell
guilda health
```

Solo lee. Revisa el arranque (cuánto tardó y qué lo frenó), las apps de inicio, la memoria, los discos,
los días encendido, si hay un reinicio pendiente, el índice de estabilidad, los programas que fallan, el
plan de energía y la última actualización. Cada punto sale como **Ok**, **Info** o **Warn**, con un
consejo y, si hace falta, la página de Configuración que lo arregla.

El tiempo de arranque y la estabilidad solo se ven desde **PowerShell como administrador**; sin él salen
como "no registrado".

## Apps de inicio: `guilda startup`

Es lo que más acelera un PC: cada app que arranca con Windows gasta memoria y retrasa el escritorio.

```powershell
guilda startup                         # lista, activadas y desactivadas
guilda startup disable Spotify         # desactivarla
guilda startup enable Spotify          # volver a activarla
guilda startup changes                 # los cambios hechos
guilda startup undo                    # deshacer el último
guilda startup undo --id 1a2b3c4d      # deshacer uno concreto
```

- Funciona como **Configuración > Aplicaciones > Inicio**: la app sigue instalada y su entrada no se
  borra, solo se marca como desactivada. Configuración muestra el mismo estado.
- Antes de cambiar nada se guarda lo que había en `%LOCALAPPDATA%\GuildaOS\startup-journal.json`, y
  `undo` lo vuelve a poner tal cual.
- Las entradas de **Seguridad de Windows** no se pueden desactivar.
- Las apps de **todos los usuarios** (marcadas así en la lista) necesitan PowerShell como administrador.
- Si dos entradas se llaman igual, añade `--location` (`UserRun`, `MachineRun`, `MachineRun32`,
  `UserFolder`, `CommonFolder`), como sale en la lista.

## Modo juego: `guilda gamemode`

```powershell
guilda gamemode on        # antes de jugar
guilda gamemode status
guilda gamemode off       # al terminar: deja todo como estaba
```

`on` hace tres cosas, y `off` deshace las que hizo:

1. Pone el plan **Alto rendimiento**, si el PC lo tiene. Muchos portátiles solo tienen *Equilibrado*;
   entonces no cambia nada y te lo dice. En ese caso usa el **modo de energía** de Configuración >
   Sistema > Energía (`start ms-settings:powersleep`): no hay una forma documentada de cambiarlo por
   comandos.
2. **Pausa OneDrive**, que deja de sincronizar mientras juegas.
3. **Pide que se cierren** las apps que tú elijas. Nunca las mata: si una tiene algo sin guardar, te lo
   preguntará. Escríbelas en `%LOCALAPPDATA%\GuildaOS\gamemode.json`:

```json
{ "CloseApps": ["Teams", "chrome"], "PowerPlan": true, "PauseOneDrive": true }
```

El explorador, la seguridad de Windows, los procesos del sistema y GuildaOS nunca se cierran, aunque los
pongas en la lista. El **Modo de juego de Windows** es otra cosa, y viene activado: `start
ms-settings:gaming-gamemode`.

## Medir un juego: `guilda bench`

Mide los fotogramas con **PresentMon** (de Intel, licencia MIT) y compara con la medición anterior. Así
sabes si un cambio (driver, ajuste del juego, modo juego) ha servido de verdad.

```powershell
guilda bench --process juego.exe --seconds 60 --label antes
# cambia algo
guilda bench --process juego.exe --seconds 60 --label despues
guilda bench --list
```

- Abre el juego antes y juega **la misma escena** en las dos mediciones.
- Da los FPS medios, la mediana, el **1 % bajo** y el **0,1 % bajo** (los tirones que notas) y el tiempo
  de fotograma. Un cambio de menos del 3 % sale como "ruido".
- La primera vez descarga PresentMon 2.6.1 a `%LOCALAPPDATA%\GuildaOS\tools\PresentMon` y comprueba su
  SHA-256 y que esté firmado por Intel. Si no coincide, lo borra y para.
- PresentMon necesita **PowerShell como administrador**, o tu cuenta en el grupo *Usuarios del registro
  de rendimiento* (*Performance Log Users*). Para no ejecutar como administrador, en un PowerShell
  elevado, una vez:

```powershell
Add-LocalGroupMember -SID 'S-1-5-32-559' -Member $env:USERNAME   # luego cierra sesión y vuelve a entrar
```

Los resultados se quedan en `%LOCALAPPDATA%\GuildaOS\bench`.

## Consejos de hardware para jugar: `guilda gaming`

Solo lee y aconseja:

- la **tarjeta gráfica** y la antigüedad de su driver (aviso si tiene más de 6 meses), con la app del
  fabricante: Intel tiene paquete de winget; NVIDIA y AMD, el enlace a su web;
- si el portátil tiene **dos gráficas**, cómo elegir la potente para cada juego
  (`start ms-settings:display-advancedgraphics`);
- la **memoria**: con un solo módulo funciona en un canal, y un segundo módulo igual suele dar bastante
  más rendimiento en gráficos integrados;
- si estás **con batería** (rinde menos);
- **VBS / Integridad de memoria**: en algunos juegos cuesta algo de rendimiento. Te explica qué protege.
  GuildaOS **no la desactiva nunca**: si decides hacerlo, es en Seguridad de Windows > Seguridad del
  dispositivo, y es tu decisión;
- el **Modo de juego** de Windows.

## Perfiles nuevos

Se aplican como los demás ([software](software.md)), o se eligen en el menú del primer inicio de sesión.

| Perfil | Qué lleva |
|---|---|
| `maintenance` | **Sensor de almacenamiento** activado por política, con limpieza de archivos temporales. Lo incluyen `lite`, `standard`, `full`, `business` y `gaming` |
| `business` | `standard` (navegadores, Microsoft 365, PDF) + **Teams** + mantenimiento. Las **versiones nuevas de Windows** esperan 30 días; las de seguridad no se retrasan. Opcionales: Bitwarden, WireGuard, OpenVPN |
| `gaming` | `lite` + **Steam** + mantenimiento. Opcionales: Epic Games, GOG Galaxy, Discord, Intel Driver & Support Assistant |

```powershell
.\provisioning\Invoke-GuildaProvision.ps1 -Profile business -WhatIf
.\provisioning\Invoke-GuildaProvision.ps1 -Profile gaming -IncludeOptional gaming.discord
```

El aplazamiento de Windows Update y el sensor de almacenamiento por política necesitan Windows **Pro,
Enterprise o Education**; en Home se saltan. Configuración mostrará "Tu organización administra algunas
opciones": es esto.

Las horas activas (8 a 23) y no reiniciar con alguien conectado ya venían en `base`.

## Copiar la configuración de un PC a otros

En el PC que ya tienes como quieres, desde el repositorio:

```powershell
.\provisioning\local\Export-GuildaMachineProfile.ps1 -Name Oficina -WhatIf    # qué saldría
.\provisioning\local\Export-GuildaMachineProfile.ps1 -Name Oficina            # ~\guildaos-local\Guilda.Local.Oficina
```

Usa `winget export` y crea un [paquete local](paquetes-locales.md) con las apps del repositorio de
winget que no estén ya en el perfil base (`-Includes standard` por defecto; `business`, `gaming`…). Lo
comprueba con el validador antes de terminar. Revisa el `package.psd1`, quita lo que no quieras y, en el
otro PC:

```powershell
.\provisioning\Invoke-GuildaProvision.ps1 -LocalPackage Guilda.Local.Oficina -LocalRoot D:\guildaos-local -WhatIf
.\provisioning\Invoke-GuildaProvision.ps1 -LocalPackage Guilda.Local.Oficina -LocalRoot D:\guildaos-local
```

Solo copia programas, no datos ni cuentas. Las apps de la Microsoft Store y las instaladas a mano no se
exportan.

## Lo que GuildaOS no hace (y por qué)

Muchos "optimizadores" sí lo hacen. GuildaOS no, porque o no ganan casi nada o quitan seguridad:

- desactivar servicios de Windows o la indexación;
- desactivar Defender, VBS/Integridad de memoria o las mitigaciones de Spectre/Meltdown;
- escribir valores del registro no documentados para la GPU o el juego;
- planes de energía "definitivos" creados a mano;
- matar procesos.

## Lista de aceptación (en la VM)

- [ ] `guilda health` sin y con administrador: el arranque sale como administrador.
- [ ] `guilda startup disable <app>`: Configuración > Inicio la muestra desactivada; tras cerrar sesión
      no arranca; `guilda startup undo` la deja como estaba.
- [ ] `guilda gamemode on` / `off`: el plan y OneDrive vuelven a como estaban.
- [ ] `guilda bench` sobre un juego (o una demo 3D) de 30 s; la segunda medición muestra la comparación.
- [ ] `guilda gaming` en el PC físico (en la VM no hay GPU real).
- [ ] Perfiles `business` y `gaming` con `-WhatIf` y aplicados.
- [ ] `Export-GuildaMachineProfile.ps1` en un PC configurado y el paquete aplicado en una VM limpia.
