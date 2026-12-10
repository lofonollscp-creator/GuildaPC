# Nota de aprendizaje — W10: hardening y release

## Qué hemos hecho

- **Una versión, muchos formatos.** El fichero `VERSION` es la única fuente. `Set-GuildaVersion` la escribe
  en Python (PEP 440, `1.0.0rc1`), Rust, npm y .NET (SemVer, `1.0.0-rc.1`), PowerShell (`1.0.0` +
  `Prerelease = 'rc1'`) y MSIX (`1.0.0.0`). Las pruebas fallan si algún fichero se desvía.
- **Un paquete de versión** (`GuildaOS-<versión>-win-x64.zip`). Lleva:
  - un `manifest.json` con el SHA-256 de cada fichero;
  - el instalador `Install-GuildaOS.ps1`;
  - los componentes compilados;
  - un *wheelhouse* para instalar el asistente sin descargar nada.
- **Un instalador comprobado.**
  - Compara cada fichero con el manifiesto y rechaza los ficheros de más.
  - En una versión firmada, exige la firma Authenticode de un único editor.
  - Crea un venv de Python en `Program Files`.
  - Se niega a bajar de versión y a cambiar de editor.
- **Un flujo de publicación.** Una etiqueta `v*` ejecuta las pruebas, compila, (cuando haya cuenta) firma
  con Azure Artifact Signing, genera el SBOM y las atestaciones, y deja un **borrador** de versión en
  GitHub.
- **`guilda update`.**
  - Lee GitHub Releases solo por `https` a hosts permitidos.
  - Comprueba `SHA256SUMS` y la atestación.
  - Instala con UAC a través de una copia en una carpeta de administradores
    ([ADR-0019](../decisions/0019-release.md)).
- **Guías.** Instalar y actualizar, publicar una versión, desarrollo, y "añadir un proveedor / una
  herramienta / un perfil", más el [ROADMAP](../../ROADMAP.md).

## Windows frente a Linux

| Idea | Windows | Linux | Concepto |
|---|---|---|---|
| Firmar lo que distribuyes | Authenticode (firma dentro del `.exe`/`.ps1`), certificado de una CA pública, SmartScreen | Firma del repositorio (`apt` con claves GPG, `rpm --checksig`) | Quién publica, y que no se ha cambiado |
| Sello de tiempo | RFC 3161: la firma sigue valiendo cuando caduca el certificado | GPG no lo necesita (la clave del repo dura años) | Certificados de vida corta + sello de tiempo |
| Paquete del sistema | MSI/MSIX, winget, o un zip + script | `.deb`/`.rpm` con `postinst` | Lo que instala, cómo actualiza y cómo se quita |
| Actualizar | Windows Update, winget, actualizadores propios con UAC | `apt upgrade`, `dnf upgrade` como root | Elevar solo el último paso, con datos ya comprobados |
| Entornos de Python del sistema | venv en `Program Files` | `/opt/<app>/venv`, o paquetes de la distribución | No mezclar el Python de la app con el del usuario |
| Origen de una compilación | Atestaciones de GitHub (Sigstore), SBOM | Compilaciones reproducibles (Debian), SBOM | Poder demostrar qué se compiló y con qué |

## Conceptos

- **Integridad frente a autenticidad.** Un SHA-256 dice que el fichero no ha cambiado *respecto a la
  lista*. Si el atacante cambia el zip y la lista a la vez, el hash no ayuda. La firma y la atestación
  dicen además **quién** lo hizo. Por eso las tres capas: `SHA256SUMS`, la atestación de compilación y la
  firma de código cuando haya cuenta.
- **TOCTOU otra vez.** `guilda update` comprueba el zip en tu carpeta. Cualquier proceso tuyo podría
  cambiarlo antes de que el instalador elevado lo use. La solución: el proceso elevado copia el zip a una
  carpeta en la que solo escriben los administradores, y vuelve a calcular el hash sobre esa copia.
- **Ataques de vuelta atrás.** Una versión antigua y auténtica puede tener un fallo conocido. Por eso el
  instalador no baja de versión salvo que se lo pidas, y, una vez instalada una versión firmada, no acepta
  otro editor.
- **Cadena de suministro.** Lo que compila CI depende de PyPI, npm, crates.io y acciones de terceros. El
  SBOM dice qué entró. Fijar las acciones por SHA y los *wheels* por hash es el paso siguiente (ROADMAP).
- **Federación OIDC.** GitHub firma un token que dice "soy el trabajo `release` de este repositorio", y
  Azure lo cambia por un acceso de corta duración. No hay contraseña que robar del repositorio.
- **Borrador primero.** La automatización prepara; una persona publica.

## Ejercicios

1. Ejecuta `Set-GuildaVersion -Version 1.0.0-rc.2 -WhatIf`. ¿Cuántos ficheros cambiaría? Mira por qué
   `package-lock.json` necesita dos patrones anclados y no uno.
2. Compila el paquete en Windows (`tools/release/Build-GuildaRelease.ps1`). Cambia un carácter de
   `layer\provisioning\profiles\base.psd1` y ejecuta `Install-GuildaOS.ps1 -WhatIf`. ¿Qué dice? Añade un
   fichero nuevo: ¿lo detecta?
3. Calcula el hash del zip y compáralo con `SHA256SUMS`. Si tienes `gh`, ejecuta
   `gh attestation verify` sobre el zip de una versión publicada. ¿Qué datos del flujo aparecen?
4. Instala la rc.1 en la VM. Intenta instalar encima un paquete con una versión menor: ¿qué responde?
   Repite con `-AllowDowngrade`.
5. Lee `Update-GuildaOS.ps1`. Explica con tus palabras por qué no basta con comprobar el hash en
   `%LOCALAPPDATA%`, y qué SDDL tiene la carpeta `ProgramData\GuildaOS\updates`. Compruébalo con `icacls`.
6. Abre el SBOM (`*.cdx.json`) de una versión. ¿Cuántos paquetes de Python incluye? ¿Encuentras
   `guilda-core` y su versión?
7. Lee la guía de firma ([publicar una versión](../user/es/publicar-una-version.md)). Dibuja el camino de
   confianza: credencial federada → token de Azure → perfil de certificado → firma → sello de tiempo →
   `Get-AuthenticodeSignature`.
8. Compara: en Debian, ¿cómo sabe `apt` que un `.deb` viene del repositorio oficial? ¿Qué papel cumple
   allí el fichero `Release.gpg`, y cuál sería su equivalente en GuildaOS?
