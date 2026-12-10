# Tus propios cambios en GuildaOS: paquetes locales (W9)

GuildaOS permite que tú, o el asistente, cambiéis el sistema de forma que el cambio sobreviva a las
actualizaciones y pueda viajar a una nueva ISO de instalación. Cada cambio vive en un **paquete local**:

- un perfil de aprovisionamiento (`package.psd1`): ajustes propios, más los ajustes de serie que quieras
  sustituir;
- opcionalmente, un **módulo de PowerShell** con tus funciones;
- opcionalmente, archivos de datos (`files\…`): texto, JSON, imágenes. Aquí no se admiten scripts ni
  programas.

> Pruébalo todo antes en la VM de pruebas ([guía](vm-de-pruebas.md)).

## 1. Dónde viven

| Lugar | Qué | Quién lo escribe |
|---|---|---|
| `%USERPROFILE%\guildaos-local\packages\Guilda.Local.<Nombre>\` | Tus paquetes, en un **repositorio git**. Cada cambio es un commit. | Tú, o el asistente con tu permiso |
| `%ProgramData%\GuildaOS\overlay\packages\` | Paquetes aplicados a este PC. Las actualizaciones nunca los pisan. | Solo GuildaPrivSvc, cuando confirmas |
| `%ProgramData%\GuildaOS\builds\out\` | Las ISO que construyes | Solo GuildaPrivSvc |

Crea el repositorio una vez:

```powershell
guilda local init
```

El comando también añade la carpeta de paquetes a tu `PSModulePath`, así que el módulo que escribas está
disponible en cada terminal **nuevo**.

## 2. Hacer un cambio con el asistente

Pídelo con tus palabras, por ejemplo: *"añade una función `Get-DiskReport` que muestre el espacio libre
de cada unidad"*. El asistente:

1. escribe el módulo, y **siempre te pregunta antes**, sea cual sea tu perfil de autonomía;
2. valida el paquete: formato, ajustes y un análisis de órdenes prohibidas. El análisis nunca ejecuta el
   código;
3. guarda el cambio como un commit en el repositorio.

En un terminal nuevo la función ya está: `Get-DiskReport`.

Órdenes útiles:

```powershell
guilda local list                             # tus paquetes y sus archivos
guilda local validate Guilda.Local.MyTools    # comprobar uno
guilda local history                          # los últimos commits
guilda local undo 1a2b3c4d5e6f                # deshacer un commit (git revert)
guilda local delete Guilda.Local.MyTools      # borrar un paquete (undo lo recupera)
```

### Lo que un módulo no puede hacer

GuildaOS rechaza un módulo que intente:

- tocar Defender, el firewall, SmartScreen, BitLocker, el arranque, los discos, las cuentas o los
  permisos;
- ejecutar otro código: `Invoke-Expression`, `Add-Type`, descargas, `cmd`, `msiexec`, otros procesos de
  PowerShell, etc.;
- elevarse con `Start-Process -Verb RunAs`.

Esta comprobación es una red de seguridad, no un entorno aislado. Un módulo se ejecuta con **tus**
permisos. Lee lo que escribe el asistente; el historial de git muestra cada cambio.

## 3. Aplicar un paquete a todo el PC

```powershell
guilda local apply Guilda.Local.MyTools      # copiarlo al overlay (Windows pide confirmación)
```

Después, desde un PowerShell 7 elevado:

```powershell
.\provisioning\Invoke-GuildaProvision.ps1 -LocalPackage Guilda.Local.MyTools -WhatIf   # vista previa
.\provisioning\Invoke-GuildaProvision.ps1 -LocalPackage Guilda.Local.MyTools
.\provisioning\Invoke-GuildaProvision.ps1 -Undo                                        # deshacer
```

Al aplicar el paquete, su módulo se instala para todos los usuarios. Para quitar el paquete del overlay:

```powershell
guilda local unapply Guilda.Local.MyTools
```

## 4. Sustituir un ajuste de serie (overrides)

Un paquete puede incluir un perfil de serie y sustituir uno de sus ajustes por su `Id`:

```powershell
@{
    Name        = 'Guilda.Local.MyTools'
    Version     = '1.0.0'
    Description = 'Mis ajustes'
    Includes    = @('base')
    Overrides   = @('privacy.tips')
    Settings    = @(
        @{ Id = 'privacy.tips'; Type = 'Registry'; Hive = 'User'; Path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
           Name = 'SubscribedContent-338389Enabled'; Kind = 'DWord'; Value = 1; Description = 'Quiero los consejos.' }
        @{ Id = 'local.mytools.note'; Type = 'File'; Description = 'Una nota'; Source = 'files/note.txt'; Destination = '{GuildaData}\local\note.txt' }
    )
}
```

Tus ajustes propios deben llamarse `local.<nombre>.*`.

GuildaOS **nunca mezcla** tu ajuste con el de serie. Cada vez que aplicas el paquete muestra los dos:

```text
Override privacy.tips: shipped Hive="User"; Id="privacy.tips"; Kind="DWord"; Name="SubscribedContent-338389Enabled"; …; Value=0
           local   Hive="User"; Id="privacy.tips"; Kind="DWord"; Name="SubscribedContent-338389Enabled"; …; Value=1
```

Así, después de una actualización ves si el ajuste de serie cambió y decides si mantienes el tuyo. El
asistente puede leer esa diferencia y proponer un cambio, y te preguntará antes.

## 5. Construir una ISO con tus paquetes

Necesitas la ISO **oficial** de Windows 11 en una unidad local. Su hash debe estar en la lista de
GuildaOS.

```powershell
guilda local build Guilda.Local.MyTools --iso D:\iso\Win11_26H2_Spanish_x64.iso --edition "Windows 11 Pro"
guilda local build-status        # etapa y últimas líneas del registro
guilda local build-cancel        # pararla (la imagen de trabajo se descarta)
```

- Windows pide confirmación y muestra la ISO, la edición y los paquetes.
- Los paquetes deben estar aplicados antes (`guilda local apply`). La construcción usa la copia del
  overlay.
- Solo hay una construcción a la vez. Tarda un rato, porque DISM trabaja sobre la imagen.
- La ISO queda en `%ProgramData%\GuildaOS\builds\out\`.
- Estas ISO **no tienen instalación automática**. El instalador de Windows te pregunta todo como
  siempre. Nada borra un disco por sí solo.
- Después de instalar, aplica tus paquetes, que viajaron en `%ProgramData%\GuildaOS\layer\local`:
  `Invoke-GuildaProvision.ps1 -LocalPackage Guilda.Local.MyTools`.

La ISO es para ti: no la publiques (contiene Windows).

## 6. Límites

- Nombres: `Guilda.Local.` seguido de una mayúscula y letras o cifras, hasta 40 caracteres.
- Hasta 64 archivos, 256 KiB por archivo y 512 KiB por paquete.
- El asistente no puede cambiar los archivos de serie de GuildaOS, su propia política ni GuildaPrivSvc.
  Solo trabaja en `packages\`.

Diseño y motivos: [ADR-0018](../../decisions/0018-self-modification.md).
