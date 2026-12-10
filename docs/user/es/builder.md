# Crear la ISO de GuildaOS (builder W3)

El builder toma **tu ISO oficial de Windows 11**, comprueba su hash y crea en tu equipo una ISO de
instalación con las actualizaciones integradas, sin las apps promocionales del perfil `base` y con la
capa GuildaOS dentro. La ISO **solo es para ti**: no la publiques ni la compartas (ADR-0002).
**Pruébala siempre en una VM antes que en un PC físico.**

Para meter la release completa de GuildaOS en la ISO e instalarla en el primer inicio de sesión, sigue
[Construir la ISO final](iso-final.md) (ADR-0021).

## Qué necesitas

| Qué | Dónde | Por qué |
|---|---|---|
| Windows 11 con PowerShell 7 **elevado** | — | DISM necesita administrador |
| **Windows ADK**, solo la característica *Deployment Tools* | [Descarga del ADK](https://learn.microsoft.com/windows-hardware/get-started/adk-install) | trae `oscdimg.exe`, que escribe la ISO |
| La ISO oficial de Windows 11 y su SHA-256 publicado | [microsoft.com/software-download/windows11](https://www.microsoft.com/software-download/windows11) | el builder no sigue sin un hash que coincida |
| El **MSI x64 de PowerShell 7** | [Releases de PowerShell](https://github.com/PowerShell/PowerShell/releases) | se instala en el primer inicio de sesión para aplicar el perfil |
| 40 GB libres | — | medios extraídos + imagen montada + ISO |

## Pasos

1. (Opcional) Rellena `builder/manifests/updates.json` con las actualizaciones del
   [Catálogo de Microsoft Update](https://www.catalog.update.microsoft.com), ver abajo. Si lo dejas vacío,
   Windows Update se encargará después de instalar.
2. Revisa el plan sin cambiar nada:
   ```powershell
   .\builder\New-GuildaIso.ps1 -IsoPath D:\iso\Win11_26H2_Spanish_x64.iso -ExpectedSha256 <sha256> `
       -ImageName 'Windows 11 Pro' -PowerShellMsiPath D:\dl\PowerShell-7.x.y-win-x64.msi -WhatIf
   ```
3. ISO para la **VM**, desatendida (pide la contraseña dos veces y **borra el disco 0**):
   ```powershell
   .\builder\New-GuildaIso.ps1 -IsoPath D:\iso\Win11_26H2_Spanish_x64.iso -ExpectedSha256 <sha256> `
       -ImageName 'Windows 11 Pro' -PowerShellMsiPath D:\dl\PowerShell-7.x.y-win-x64.msi `
       -UnattendUserName guilda -DiskMode WipeDisk0 -ConfirmWipeDisk0 -NoBootPrompt
   ```
   Sin `-UnattendUserName`, la instalación es interactiva (Setup te pregunta todo).
4. El resultado queda en `out\GuildaOS-26H2-<id>.iso` junto a su `.sha256`. El informe de cada etapa,
   en `work\<id>\build.json`.

| Etapa | Qué hace |
|---|---|
| 01 verify | administrador, espacio, `oscdimg`, hash de la ISO, manifiesto, firma del MSI; con `-ReleaseBundlePath`, también el zip de la release (`SHA256SUMS`, cada archivo, firma, versión) y el instalador de Python |
| 02 extract | copia los medios y elige la edición (convierte `install.esd` en `install.wim`) |
| 03 mount | monta la imagen |
| 04 updates | descarga, comprueba SHA-256 y firma, e integra las actualizaciones |
| 05 debloat | quita las apps del perfil `base` (nunca la Tienda, winget, Seguridad de Windows ni WebView2) |
| 06 inject | copia GuildaOS a `C:\ProgramData\GuildaOS` (+ MSI de PowerShell, drivers y, si los das, el bundle de la release y el instalador de Python) |
| 07 unattend | `autounattend.xml` con tu cuenta local; en el primer inicio: PowerShell 7, Python y GuildaOS (con bundle) y el perfil |
| 08 cleanup | limpieza del almacén de componentes (sin `/ResetBase`, se puede desinstalar actualizaciones) |
| 09 export | guarda, desmonta y exporta solo tu edición |
| 10 iso | ISO híbrida BIOS + UEFI con los archivos de arranque **originales firmados** |

Si algo falla con la imagen montada, se desmonta descartando los cambios. Para repetir desde una etapa
(por ejemplo, tras instalar el ADK): `.\builder\New-GuildaIso.ps1 -Resume <id> -From 10`. Con instalación
desatendida no se puede reanudar en la etapa 7 o antes (habría que volver a pedir la contraseña).

## Rellenar `updates.json`

Para cada actualización del mes (x64, tu versión de Windows), busca la KB en el Catálogo, descarga el
`.msu` y anota su SHA-256 (`Get-FileHash archivo.msu`). Tipos: `SSU`, `Checkpoint`, `LCU`, `DotNet`.
Si la LCU necesita una *checkpoint* anterior, añádela con un `order` menor: se guarda en la misma
carpeta y DISM la aplica sola. Solo se aceptan URL HTTPS de los servidores de Microsoft Update.

```json
{ "kb": "KB5072033", "title": "2026-12 Cumulative Update for Windows 11 Version 26H2 for x64",
  "kind": "LCU", "order": 20, "windowsVersion": "26H2", "arch": "x64",
  "url": "https://catalog.s.download.windowsupdate.com/...msu", "fileName": "windows11.0-kb5072033-x64.msu",
  "sha256": "<64 hex>", "source": "https://www.catalog.update.microsoft.com/Search.aspx?q=KB5072033", "verifiedOn": "2026-12-10" }
```

(El ejemplo es ilustrativo: copia los datos reales del Catálogo.)

## Probar en la VM

```powershell
$sha = (Get-Content out\GuildaOS-26H2-<id>.iso.sha256).Split(' ')[0]
New-GuildaTestVM -Name guilda-w3 -IsoPath out\GuildaOS-26H2-<id>.iso -ExpectedSha256 $sha
```

Comprueba: arranca con Secure Boot, se instala sin preguntas, inicias sesión y tras unos minutos
`C:\ProgramData\GuildaOS\logs\firstlogon.log` muestra el perfil aplicado; Windows Update funciona;
Seguridad de Windows está activa. Haz una instantánea antes de cada prueba.

## Antes de un PC físico (lista genérica, spec 16.7)

- [ ] La misma ISO ha pasado la prueba en VM.
- [ ] Copia de seguridad completa verificada del PC; clave de recuperación de BitLocker guardada **fuera** del PC.
- [ ] ISO **interactiva** (sin `-DiskMode WipeDisk0`): eliges la partición tú.
- [ ] Drivers de red/almacenamiento del fabricante en `builder\drivers\` si el instalador no ve el disco.
- [ ] USB: Rufus o la herramienta de Microsoft; si el USB es FAT32 y `install.wim` pasa de 4 GB, hay que
      dividirlo (`Split-WindowsImage`) o usar un USB NTFS con UEFI:NTFS. No desactives Secure Boot.
- [ ] Al terminar, borra la ISO desatendida: contiene la contraseña (codificada en Base64, no cifrada).
