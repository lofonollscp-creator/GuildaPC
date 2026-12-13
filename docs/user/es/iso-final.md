# Construir la ISO final de GuildaOS

Esta guía crea **una sola ISO** que instala tu Windows 11 oficial con las actualizaciones del mes,
GuildaOS completo (asistente, GuildaPrivSvc, bandeja con Ctrl+Alt+Space, módulo de PowerShell, ventana de
chat e integración con Claude Code) y, en el primer inicio de sesión, el perfil que elijas en un menú que
te recomienda uno según el PC. Lo único que escribes es la contraseña de tu cuenta y ese número. Las decisiones están en [ADR-0021](../../decisions/0021-release-in-iso.md).

> La ISO es **solo para ti**: no la publiques ni la compartas (ADR-0002). Contiene tu contraseña en
> Base64, no cifrada. **Pruébala primero en una VM** y solo después en un PC físico.

## 0. Qué necesitas en el equipo donde construyes

| Qué | Dónde |
|---|---|
| Windows 11 con **PowerShell 7.4+** ejecutado **como administrador** | — |
| `git` y la [CLI de GitHub](https://cli.github.com) (`gh`), con sesión iniciada | `winget install Git.Git GitHub.cli` |
| **Windows ADK**, solo la característica *Deployment Tools* | [Descarga del ADK](https://learn.microsoft.com/windows-hardware/get-started/adk-install) |
| **Hyper-V** activado, para la VM de pruebas | Características de Windows |
| **60 GB libres** (el builder exige 40; el resto es para el bundle, la caché de actualizaciones y la ISO) | — |

## 1. Publica la release y bájala

La ISO lleva **los mismos bytes que la release**, no una compilación local.

1. Crea la etiqueta en la cabeza de la rama (debe incluir este ADR-0021) y súbela:
   ```powershell
   git fetch origin claude/optimistic-maxwell-529zsg
   git tag -a v1.0.0-rc.2 FETCH_HEAD -m 'GuildaOS 1.0.0-rc.2'
   git push origin v1.0.0-rc.2
   ```
   `v1.0.0-rc.1` no llegó a dar release (el shell de WinUI no se publicaba); la rc.2 lo corrige. Nunca
   muevas una etiqueta ya subida: para otro intento, sube el número de versión (`Set-GuildaVersion`, ver
   [publicar una versión](publicar-una-version.md)) y etiqueta esa.
2. Espera a que termine el workflow **release** (pestaña Actions). Deja un **borrador** de release con
   `GuildaOS-1.0.0-rc.2-win-x64.zip`, `SHA256SUMS` y el SBOM.
3. Descarga el zip y `SHA256SUMS` **en la misma carpeta**, y comprueba la atestación de compilación:
   ```powershell
   gh release download v1.0.0-rc.2 --repo <propietario>/<repo> --pattern 'GuildaOS-*-win-x64.zip' --pattern SHA256SUMS --dir D:\dl
   gh attestation verify D:\dl\GuildaOS-1.0.0-rc.2-win-x64.zip --repo <propietario>/<repo>
   ```
   La rc.2 no lleva firma de código, así que la atestación es lo que prueba que el zip salió de tu
   workflow.

## 2. Prepara el repositorio en la etiqueta

El builder exige que la versión del bundle sea la del repositorio:

```powershell
git clone https://github.com/<propietario>/<repo> D:\GuildaPC
cd D:\GuildaPC
git checkout v1.0.0-rc.2
```

## Atajo: todo en un comando

Con el repositorio en la etiqueta (paso 2) y tu ISO de Windows descargada, `New-GuildaFinalIso.ps1` hace
el resto de esta guía:

- baja el zip de la release y `SHA256SUMS`, y comprueba la atestación;
- baja el MSI de PowerShell 7.6.11 y Python 3.14.11 (sus firmas las comprueba la etapa 01);
- lanza el builder con todos los componentes. En el primer inicio de sesión, un menú pregunta el perfil;
  `-Profile standard` (o `base`, `lite`, `full`, `business`, `gaming`) lo fija sin menú.

```powershell
# Primero sin construir nada (descarga y comprueba todo):
.\builder\New-GuildaFinalIso.ps1 -IsoPath D:\iso\Win11_26H2_Spanish_x64.iso -ExpectedSha256 <sha256> -UnattendUserName guilda -Target VM -WhatIf
# La ISO para la VM:
.\builder\New-GuildaFinalIso.ps1 -IsoPath D:\iso\Win11_26H2_Spanish_x64.iso -ExpectedSha256 <sha256> -UnattendUserName guilda -Target VM
```

`-Target PC` hace la versión para el PC físico (Setup te pregunta el disco). `-RunId <id>` toma el
bundle del artefacto de una ejecución del workflow en lugar de la release. Una ejecución a mano
(Actions → *release* → *Run workflow*) compila y atestigua sin crear release, pero GitHub solo la ofrece
cuando `release.yml` está en la rama por defecto del repositorio. Después sigue en el paso 5
("Qué comprobar").

## 3. Descarga lo demás (todo oficial)

| Archivo | Dónde | Cuál |
|---|---|---|
| ISO de Windows 11 **26H2 x64** en tu idioma | [microsoft.com/software-download/windows11](https://www.microsoft.com/software-download/windows11) | apunta el **SHA-256** que da la página de descarga |
| MSI de **PowerShell 7** x64 | [Releases de PowerShell](https://github.com/PowerShell/PowerShell/releases) | `PowerShell-7.x.y-win-x64.msi` |
| Instalador de **Python 3.14** de 64 bits | [python.org/downloads/windows](https://www.python.org/downloads/windows/) | el *Windows installer (64-bit)*, `python-3.14.z-amd64.exe` (no la versión de prueba ni el gestor de instalación) |

El builder comprueba el hash de la ISO, que el MSI está firmado por Microsoft y que el instalador de
Python está firmado por la *Python Software Foundation* y es 3.14, la versión del wheelhouse.
`builder/manifests/updates.json` ya trae las actualizaciones de diciembre de 2026 para 26H2.

## 4. Revisa el plan (no cambia nada)

```powershell
$common = @{
    IsoPath             = 'D:\iso\Win11_26H2_Spanish_x64.iso'
    ExpectedSha256      = '<sha256 de la página de Microsoft>'
    ImageName           = 'Windows 11 Pro'
    PowerShellMsiPath   = 'D:\dl\PowerShell-7.x.y-win-x64.msi'
    ReleaseBundlePath   = 'D:\dl\GuildaOS-1.0.0-rc.2-win-x64.zip'
    PythonInstallerPath = 'D:\dl\python-3.14.z-amd64.exe'
    FirstLogonProfile   = 'ask'    # the menu; or base, lite, standard, full, business, gaming
}
.\builder\New-GuildaIso.ps1 @common -WhatIf
```

Se ejecuta la etapa 01 entera, que comprueba la ISO, el zip y su `SHA256SUMS`, cada archivo del bundle,
la versión, Python y el MSI, y se lista el plan. Si algo no cuadra, el mensaje dice qué hacer.

## 5. ISO para la VM y prueba

La versión para la VM **borra el disco 0 sin preguntar** y arranca sin "pulsa una tecla":

```powershell
.\builder\New-GuildaIso.ps1 @common -UnattendUserName guilda -DiskMode WipeDisk0 -ConfirmWipeDisk0 -NoBootPrompt -BuildId final-vm
```

Te pide la contraseña dos veces. Al terminar:

```powershell
Import-Module .\tools\vm\hyperv\GuildaTestVM.psm1
$sha = (Get-Content out\GuildaOS-26H2-final-vm.iso.sha256).Split(' ')[0]
New-GuildaTestVM -Name guilda-final -IsoPath out\GuildaOS-26H2-final-vm.iso -ExpectedSha256 $sha `
    -DiskSizeGB 160 -MemoryGB 8 -NestedVirtualization
Start-VM guilda-final
```

`-MemoryGB`: la mitad de la memoria de tu PC (8 en un PC de 16 GB, 16 en uno de 32); `Test-GuildaHardware.ps1`
te lo dice ([compatibilidad](compatibilidad.md)). `-NestedVirtualization` hace falta para que Hyper-V y
WSL2 del perfil `full` funcionen dentro de la VM. La VM necesita red: el perfil instala software con winget.

**Qué comprobar** (en la VM, tras el primer inicio de sesión; el perfil `full` tarda bastante):

- [ ] Al llegar al escritorio se abre el menú de perfiles, con uno marcado como recomendado; elige uno
      (para probarlo todo, `4`, `full`) y acepta la ventana de UAC.

- [ ] Arranca con Secure Boot y se instala sin preguntas.
- [ ] `C:\ProgramData\GuildaOS\logs\python-install.log` termina sin error y `py -3.14 --version` responde.
- [ ] `C:\ProgramData\GuildaOS\logs\guildaos-install.log` termina con *GuildaOS 1.0.0-rc.2 is installed*.
- [ ] `C:\ProgramData\GuildaOS\logs\firstlogon-steps.log` muestra los pasos en orden, y `hardware.json` la
      comprobación del hardware. La ventana del perfil termina sin errores.
- [ ] Reinicia (Hyper-V y WSL lo piden). Al volver: el icono de Guilda en la bandeja, Ctrl+Alt+Space
      abre el chat, `guilda providers` responde en una terminal nueva, `Get-Service GuildaPrivSvc` está
      *Running*, y *Guilda chat (Tauri)* aparece en Inicio.
- [ ] Seguridad de Windows activa, Windows Update funciona, BitLocker y Secure Boot sin tocar.
- [ ] Configura un proveedor del asistente ([asistente](asistente.md)). La ISO no lleva claves.

Haz una instantánea antes de cada prueba (`Save-GuildaVMBaseline`).

¿Prefieres VMware Workstation Pro? Sigue [Probar la ISO en VMware](vm-vmware.md) en lugar de los comandos de Hyper-V.

## 6. ISO para el PC físico

Solo cuando la VM haya pasado todo, y después de comprobar ese PC con
`.\provisioning\hardware\Test-GuildaHardware.ps1` ([compatibilidad](compatibilidad.md)): si avisa de Intel VMD/RST
o de wifi, añade sus controladores con `-DriverPath`; si la licencia es Home, usa `-ImageName 'Windows 11 Home'`. Para un PC, **no** uses `WipeDisk0`: con `Interactive`, Setup te deja
elegir el disco. Quita también `-NoBootPrompt`, para que el PC no arranque del USB por error.

```powershell
.\builder\New-GuildaIso.ps1 @common -UnattendUserName <tu-usuario> -BuildId final-pc
```

Graba `out\GuildaOS-26H2-final-pc.iso` en un USB (Rufus en modo DD o la herramienta que uses, sin que
modifique los archivos de arranque). Al acabar, borra la ISO y la carpeta `work\final-pc`: contienen tu
contraseña en Base64.

## Si algo falla

| Síntoma | Qué hacer |
|---|---|
| La etapa 01 rechaza el bundle (*SHA-256 mismatch*, *Changed: …*) | vuelve a descargar el zip y `SHA256SUMS` del mismo borrador de release |
| *The bundle is GuildaOS X, but this checkout is Y* | `git checkout vX` |
| *built for Python 3.14, but the installer is Python 3.13* | descarga el instalador 3.14 de 64 bits |
| GuildaOS no quedó instalado en la VM | mira `guildaos-install.log`, y desde PowerShell 7 elevado ejecuta `C:\ProgramData\GuildaOS\setup\bundle\Install-GuildaOS.ps1 -Component Runtime,PrivSvc,Shell,Terminal,Chat,ClaudeCode` |
| El perfil falló sin red, o cerraste el menú | conecta la red y ejecuta `pwsh -File C:\ProgramData\GuildaOS\layer\provisioning\Select-GuildaProfile.ps1` |
| El menú no apareció | lo mismo; mira `firstlogon-steps.log` y `firstlogon.log` |
| Falta el ADK al final | instálalo y repite solo la etapa 10: `.\builder\New-GuildaIso.ps1 -Resume <id> -From 10` |

Más detalles de cada etapa en [el builder](builder.md).
