# ¿Puede este PC con GuildaOS?

GuildaOS es Windows 11 oficial con una capa encima. Lo que pide Windows 11 lo pide también GuildaOS, y
además un mínimo propio para que el asistente y los programas vayan con soltura.

## Requisitos

| | Windows 11 (mínimo de Microsoft) | GuildaOS (mínimo) | Para el perfil `full` |
|---|---|---|---|
| Procesador | 64 bits, 2 núcleos, de la lista de Windows 11 | **4 núcleos**, x64 | 4 núcleos o más, virtualización activada |
| Memoria | 4 GB | **8 GB** | **16 GB** |
| Disco | 64 GB | **128 GB**, mejor SSD | 256 GB SSD |
| Firmware | UEFI con arranque seguro | igual | igual |
| TPM | 2.0 | igual | igual |

GuildaOS solo tiene release para **x64**: no sirve en PCs ARM (Snapdragon). Tampoco se salta los
requisitos de Windows 11 ni la activación.

## Qué perfil le va a cada PC

Al primer inicio de sesión, un menú te deja elegir el perfil y te marca el recomendado para ese PC:

| PC | Perfil recomendado | Qué lleva |
|---|---|---|
| 16 GB o más, 4 núcleos, 128 GB, virtualización | `full` | todo: navegadores, Microsoft 365, desarrollo, WSL2, Hyper-V |
| 8 a 16 GB | `standard` | navegadores y ofimática, sin herramientas de desarrollo |
| 8 GB con 2 núcleos o disco pequeño | `lite` | lo esencial: PowerShell 7, PowerToys, Git, 7-Zip, KeePassXC, VLC, Claude Desktop |
| menos de 8 GB | `base` | GuildaOS y la capa de privacidad, sin programas |

El menú también ofrece `business` (un PC de trabajo: `standard` + Teams, Windows Update sin sorpresas) y
`gaming` (`lite` + Steam). Piden 8 GB, como `standard`. El menú no los recomienda solo: depende del uso,
no del hardware. Más en [rendimiento](rendimiento.md).

Puedes elegir otro: si es más pesado que el recomendado, el menú avisa de que irá lento. Con `0` no se
aplica ninguno, y puedes elegirlo después con:

```powershell
pwsh -File "$env:ProgramData\GuildaOS\layer\provisioning\Select-GuildaProfile.ps1"
```

Si construyes la ISO con `-Profile standard` (o cualquier otro), no hay menú y se aplica ese perfil.

## Comprobar un PC

Desde el repositorio, en el **PC donde vas a instalar** (antes de construir su ISO) y en el PC que va a
alojar la VM de pruebas, en un PowerShell 7 **como administrador**:

```powershell
.\provisioning\hardware\Test-GuildaHardware.ps1
```

Solo lee: no cambia nada del PC. Sin administrador, el TPM, el arranque seguro y BitLocker salen como
desconocidos. Cada punto sale con un estado:

| Estado | Qué significa |
|---|---|
| **Ok** | bien |
| **Info** | para que lo sepas |
| **Warn** | funciona con un coste, o hay que hacer algo antes |
| **Fail** | así no se puede instalar |

Al final dice el perfil recomendado y cuánta memoria darle a la VM de pruebas si ese PC la aloja.
`-OutFile D:\hardware.json` lo guarda también en JSON.

### Los avisos más habituales

| Aviso | Qué hacer |
|---|---|
| **Controlador Intel RST/VMD** (portátiles Intel recientes) | El programa de instalación puede no ver el disco. Descarga el controlador *Intel Rapid Storage Technology* (o *VMD*) de la web del fabricante del PC, descomprímelo en `builder\drivers` y construye la ISO con `-DriverPath builder\drivers` ([builder](builder.md)). |
| **Solo wifi** | Los perfiles instalan programas por internet en el primer inicio de sesión. Si tras instalar no hay wifi, añade el controlador de wifi del fabricante a `builder\drivers`, o usa un adaptador Ethernet USB. GuildaOS sigue instalado sin red; el perfil se puede repetir luego. |
| **Licencia del firmware: Home** | La ISO instala Windows 11 Pro, que no se activa con una clave Home. Construye la ISO con `-ImageName 'Windows 11 Home'` (sin Hyper-V ni Windows Sandbox: los perfiles se los saltan) o compra una licencia Pro. |
| **Falta el certificado de arranque de 2023** | Los medios de 2026 pueden dar *Secure Boot violation*. Antes de instalar, pasa Windows Update y las actualizaciones de firmware del fabricante, y vuelve a comprobarlo. No desactives el arranque seguro. |
| **BitLocker activo** | Antes de reinstalar, guarda la clave de recuperación fuera del PC (cuenta Microsoft, papel o USB). |
| **Virtualización desactivada** | Actívala (Intel VT-x o AMD-V) en la configuración UEFI. Sin ella no hay WSL2, Hyper-V ni Windows Sandbox, y el menú no recomienda `full`. |
| **Seguridad basada en virtualización activa** | Bien, déjala así. Solo afecta a VMware y VirtualBox: sin virtualización anidada dentro de sus VMs ([VMware](vm-vmware.md)). |

## El PC que aloja la VM de pruebas

La VM se lleva **la mitad de la memoria** del PC, entre 4 y 16 GB, y como mucho la mitad de los núcleos:

| Memoria del PC | Memoria de la VM | Perfil que se puede probar con soltura |
|---|---|---|
| 8 GB | 4 GB | `base` o `lite` |
| 16 GB | 8 GB | todos; `full` va algo lento |
| 32 GB o más | 16 GB | todos |

Antes de arrancar la VM, cierra lo que no uses: el navegador con muchas pestañas puede ocupar varios GB.

## Ejemplo: un portátil con Intel Core Ultra 5 125U y 16 GB

Es el PC del propietario del proyecto (diciembre de 2026). Según el Administrador de tareas: 12 núcleos y
14 procesadores lógicos, 16 GB (15,3 utilizables), SSD NVMe, virtualización habilitada y VMware ya
instalado.

- **El procesador:** la [lista de Microsoft](https://learn.microsoft.com/windows-hardware/design/minimum/supported/windows-11-supported-intel-processors)
  no lo nombra por modelo. Tiene una fila *Core Processors (Series 1)* y dice que los procesadores nuevos
  que cumplan los mismos principios se consideran compatibles. El portátil ya funciona con Windows 11, y
  el programa de instalación lo vuelve a comprobar.
- **Instalar GuildaOS en él:** cumple el mínimo y lo recomendado para `full`. Antes de construir su ISO,
  ejecuta `Test-GuildaHardware.ps1` como administrador para confirmar el TPM, el arranque seguro con el
  certificado de 2023, la licencia del firmware y, sobre todo, si usa **Intel VMD** (frecuente en
  portátiles con Core Ultra): si sale ese aviso, la ISO para este PC necesita el controlador RST del
  fabricante.
- **Como anfitrión de la VM de pruebas:** dale **8 GB** (no 16) y **4 núcleos**. Con 11,5 GB ya en uso
  antes de arrancarla, cierra programas primero. Si Windows tiene activa la *Integridad de memoria*
  (lo normal en estos portátiles), en VMware no habrá virtualización anidada: Hyper-V y WSL2 del perfil
  `full` se prueban en la VM de Hyper-V.
- **PCs más sencillos:** con 8 GB y 4 núcleos el menú recomienda `standard`; con menos, `lite` o `base`.
