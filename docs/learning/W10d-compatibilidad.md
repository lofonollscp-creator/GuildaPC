# W10d — Compatibilidad: comprobar el PC y elegir el perfil al instalar

La ISO final instalaba siempre el perfil `full`, que pide 16 GB. Para que GuildaOS sirva también en PCs
más sencillos, ahora hay tres piezas nuevas:

- un comprobador de hardware que **solo lee**;
- un menú en el primer inicio de sesión que recomienda un perfil;
- dos perfiles intermedios, `lite` y `standard`.

Decisiones en la enmienda de [ADR-0021](../decisions/0021-release-in-iso.md).

## Qué hay que entender

**Leer no es tocar.** `Test-GuildaHardware.ps1` consulta CIM/WMI, el TPM, las variables UEFI del arranque
seguro y BitLocker, pero no cambia nada. De la licencia del firmware lee solo la *descripción* de la
edición, nunca la clave: CIM permite pedir una sola propiedad (`-Property`). En Linux sería como leer
`/sys/firmware/efi`, `dmidecode` o `mokutil --sb-state` sin escribir en ellos.

**Algunas cosas solo se ven como administrador.** Sin elevación, el TPM, el arranque seguro y BitLocker
salen como "desconocido", y el script lo dice en vez de inventárselo. Por eso el primer inicio comprueba el
hardware en el paso elevado y guarda el informe, y el menú, que corre como el usuario, lo reutiliza.

**La memoria "instalada" no es la que ves.** Un PC de 16 GB muestra 15,3 en el Administrador de tareas,
porque el firmware y los gráficos integrados se reservan una parte. Los umbrales comparan al 90 %.

**Asíncrono frente a síncrono.** Microsoft documenta que los *FirstLogonCommands* arrancan a la vez, sin
esperar unos a otros. Si el MSI de PowerShell aún se está instalando cuando se lanza `pwsh`, ese paso
falla. La solución es un solo comando que ejecuta un `.cmd`, y dentro de él cada paso espera al anterior.
Los instaladores son programas gráficos, y `cmd` no siempre espera a esos, así que se lanzan con
`start "" /wait`. En Linux es la diferencia entre `cmd1 & cmd2` y `cmd1 && cmd2`, o entre unidades de
systemd con y sin `After=`.

**Ventanas que nadie ve.** Los comandos del primer inicio se ejecutan antes del escritorio, así que un menú
lanzado ahí podría quedar oculto. El paso elevado comprueba si `explorer.exe` ya está en la sesión: si lo
está, abre el menú; si no, lo deja en `HKCU\...\RunOnce`, que el Explorador ejecuta una vez al arrancar.

**Controladores de almacenamiento.** Muchos portátiles Intel recientes vienen con *VMD* activado. Sin el
controlador *Intel RST*, el programa de instalación no ve el disco NVMe. GuildaOS no toca la BIOS: pide el
controlador del fabricante y lo inyecta con `-DriverPath`. En Linux pasa lo mismo cuando el initramfs no
lleva el módulo `vmd`.

## Ejercicios

1. Ejecuta `.\provisioning\hardware\Test-GuildaHardware.ps1` en tu portátil, primero sin y luego con
   administrador. ¿Qué puntos cambian de *Info* a otro estado, y por qué?
2. Con `-PassThru`, mira `inventory.MemoryGB` y compáralo con el Administrador de tareas. Calcula qué
   memoria recomendaría para la VM (`recommendation.VmMemoryGB`) un PC de 12 GB y otro de 24 GB, y
   compruébalo con un inventario inventado en Pester.
3. Busca en el Administrador de dispositivos, en *Controladoras de almacenamiento*, si tu PC tiene "Intel
   RST VMD Controller". Si es así, ¿dónde está el controlador en la web de tu fabricante?
4. Escribe un `.cmd` con dos líneas: `start "" notepad` y `echo fin`. Después cambia la primera por
   `start "" /wait notepad`. ¿Qué cambia? Relaciónalo con el bug de los *FirstLogonCommands*.
5. Linux: ¿cómo comprobarías el TPM 2.0 (`/sys/class/tpm/tpm0/tpm_version_major`), el arranque seguro
   (`mokutil --sb-state`) y la virtualización (`grep -E 'vmx|svm' /proc/cpuinfo`)?
