# Nota de aprendizaje — W9: auto-modificación con paquetes locales

## Qué hemos hecho

- **Paquetes locales** (`provisioning/local/`). Una carpeta `Guilda.Local.<Nombre>` con:
  - un perfil de aprovisionamiento;
  - un módulo de PowerShell opcional;
  - archivos de datos.

  El comprobador valida el formato, los ajustes y el código sin ejecutarlo: analiza el AST de
  PowerShell y pasa PSScriptAnalyzer.
- **Un repositorio git propio** (`%USERPROFILE%\guildaos-local`). El asistente lo edita con herramientas
  tipadas (`local_*`), cada cambio es un commit y deshacer es `git revert`. Escribir un módulo siempre
  pregunta.
- **El overlay** (`%ProgramData%\GuildaOS\overlay`). Solo lo escribe GuildaPrivSvc con `overlay.apply`,
  después de comprobar los hashes y volver a validar el paquete con su propia copia del comprobador.
- **Overrides por `Id`.** Un paquete puede sustituir un ajuste de serie. Cada vez que se aplica, se
  muestran los dos valores; nunca se mezclan.
- **ISO local** (`iso.rebuild`). GuildaPrivSvc ejecuta el builder con la ISO oficial verificada y los
  paquetes del overlay, sin `autounattend.xml`, en segundo plano y con cancelación
  ([ADR-0018](../decisions/0018-self-modification.md)).

## Windows frente a Linux

| Idea | Windows | Linux | Concepto |
|---|---|---|---|
| Dónde se buscan los módulos | `PSModulePath`; PowerShell 7 pone sus carpetas delante de las del usuario | `PYTHONPATH`, `sys.path`, `/usr/local/lib` | El orden de búsqueda decide qué código se carga |
| Cambios locales que sobreviven a las actualizaciones | Un overlay en `%ProgramData%` | `/etc` frente a `/usr`, *drop-ins* `foo.conf.d/` | Lo del sistema y lo tuyo van en sitios distintos |
| Personalizar la imagen de instalación | DISM sobre `install.wim` | `debootstrap`, `mkosi`, `archiso` | Imagen oficial + capa propia, sin tocar el arranque firmado |
| Ganchos de git | `.git\hooks\*` (ejecutables, también `.bat`/`.ps1` vía `sh`) | `.git/hooks/*` | Un repositorio puede ejecutar código al hacer commit |
| Leer código sin ejecutarlo | `[Parser]::ParseFile` → AST | `ast.parse` (Python), `bash -n` | Análisis estático: rápido, seguro e incompleto |

## Conceptos

- **Datos frente a código.** Un ajuste de registro es un dato: se puede validar y deshacer exactamente.
  Un módulo es código: solo se puede revisar. Por eso los ajustes son T1 normales y los módulos
  *siempre* preguntan.
- **Análisis estático.** El escáner mira el árbol sintáctico: qué órdenes y qué tipos de .NET aparecen.
  Detecta `Invoke-Expression`, `bcdedit` o `Start-Process -Verb RunAs`, pero no lo que el código
  construye en tiempo de ejecución. Es una red de seguridad, no una jaula.
- **TOCTOU** (*time of check to time of use*). Si compruebas un archivo y luego otro lo cambia antes de
  usarlo, la comprobación no sirve. Por eso:
  - el servicio recibe los archivos con su hash dentro del mensaje;
  - el plan de `iso.rebuild` guarda los hashes del overlay;
  - el builder vuelve a validar cada paquete.
- **Quién ejecuta qué.** El servicio solo ejecuta el comprobador y el builder de su carpeta en
  `Program Files`, que solo pueden escribir los administradores, nunca los del repositorio del usuario.
- **Sin fusiones silenciosas.** Si una actualización cambia un ajuste que tú sustituiste, no se mezcla
  nada: se te enseña la diferencia y decides tú. Una fusión automática podría deshacer sin avisar una
  corrección de seguridad.

## Ejercicios

1. `guilda local init`. Abre un terminal nuevo y mira `$env:PSModulePath -split ';'`. ¿En qué posición
   está la carpeta de paquetes y por qué no está la primera?
2. Pide al asistente una función `Get-DiskReport`. Antes de aceptar, lee el código que te enseña.
   Después ejecuta `guilda local history` y `git -C $HOME\guildaos-local show`.
3. Escribe a mano en el módulo una línea con `iex "Get-Date"` y ejecuta
   `guilda local validate Guilda.Local.<Nombre>`. Prueba también `& ('i'+'ex') 'Get-Date'`. ¿La detecta?
   ¿Por qué es difícil detectar todas las variantes?
4. Crea un gancho `.git\hooks\pre-commit` que escriba un archivo en `%TEMP%`. Haz un cambio con el
   asistente. ¿Se ejecutó el gancho? Busca en `localrepo.py` la opción que lo impide.
5. Haz un paquete que sustituya `privacy.tips` (guía, sección 4). Aplícalo con `-WhatIf` y lee la
   diferencia. ¿Qué verías si una actualización de GuildaOS cambiara el valor de serie?
6. En la VM de pruebas: `guilda local apply`, y luego `icacls C:\ProgramData\GuildaOS\overlay`. ¿Qué
   cuentas pueden escribir? Intenta copiar un archivo allí sin elevar.
7. `guilda local build` con tu paquete y la ISO oficial. Mientras tanto, ejecuta
   `guilda local build-status`. Instala la ISO en una VM nueva: ¿te pregunta todo el instalador? Aplica
   el paquete desde `layer\local` y comprueba que la función vuelve.
8. Compara: en Linux, ¿cómo harías que tus cambios en `/etc` sobrevivan a una actualización del paquete
   que los trae (piensa en `dpkg` y los archivos `.dpkg-dist`)?
