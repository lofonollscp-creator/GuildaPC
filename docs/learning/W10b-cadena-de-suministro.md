# Nota de aprendizaje — después de W10: la cadena de suministro

## Qué hemos hecho

- **Acciones fijadas por SHA.** Cada `uses:` de los flujos de GitHub apunta a un commit concreto (40
  caracteres hexadecimales), con la versión en un comentario. Una etiqueta (`v4`) se puede mover; un
  commit no. Una prueba de Pester lo vigila.
- **Dependabot con *cooldown*.** Una pull request agrupada por ecosistema y semana (acciones, npm, Cargo,
  NuGet), y solo con versiones publicadas hace al menos 7 días (14 si son *major*). Las actualizaciones de
  seguridad no esperan.
- **Wheelhouse con hashes.**
  - `tools/release/wheelhouse/requirements.txt` fija las 57 dependencias de Python del asistente, con el
    SHA-256 de cada fichero, resueltas para Windows x64 y CPython 3.14.
  - La compilación instala solo esos ficheros (`--require-hashes`) y solo *wheels* binarios, así que no
    se ejecuta ningún `setup.py` ajeno.
  - Un comprobador falla en CI si el lock y los `pyproject.toml` no cuadran
    ([ADR-0020](../decisions/0020-supply-chain.md)).

## Windows frente a Linux

| Idea | Windows / GuildaOS | Linux | Concepto |
|---|---|---|---|
| Fijar dependencias por contenido | `requirements.txt` con `--hash`, `Cargo.lock`, `package-lock.json` | `apt` comprueba los hashes del fichero `Packages` firmado | Lo que instalas es exactamente lo que revisaste |
| Resolver para otra plataforma | `uv pip compile --python-platform x86_64-pc-windows-msvc` | compilación cruzada, `dpkg --add-architecture` | Las dependencias cambian según el sistema (`sys_platform`) |
| Esperar antes de actualizar | *cooldown* de Dependabot | Debian *testing* → *stable*, repositorios "proposed" | Lo recién publicado es lo menos probado |

## Conceptos

- **Una etiqueta es un puntero mutable.** Quien controla el repositorio de una acción puede mover `v4` a
  otro commit. Si el flujo usa `@v4`, ejecutará el código nuevo con tus permisos. Con un SHA no puede.
- **Un rango de versiones es una invitación.** `anthropic>=2.19,<3` acepta cualquier versión futura. El
  lock dice cuál exactamente, y los hashes dicen qué bytes.
- **Los marcadores de plataforma.** `keyring` necesita `pywin32-ctypes` en Windows y `SecretStorage` en
  Linux. Por eso el lock se resuelve para Windows, aunque lo generes en Linux.
- **Las sdists ejecutan código al instalarse.** Construir un paquete desde su código fuente ejecuta su
  `setup.py`. `--only-binary :all:` lo evita.
- **El riesgo que queda.** El *backend* que construye nuestros propios wheels, las herramientas de prueba
  y las dependencias transitivas de NuGet todavía no están fijados por hash (ROADMAP).

## Ejercicios

1. Ejecuta `git ls-remote --tags https://github.com/actions/checkout` y busca el commit de la `v4` y el de
   la última `v4.x.y`. ¿Coinciden? Haz lo mismo con `anchore/sbom-action` y `v0`. ¿Qué pasaría si
   alguien moviera `v0`?
2. Cambia en `ci.yml` un SHA por `@v4` y ejecuta las pruebas de Pester de `tests/unit/release`. ¿Qué dice
   el fallo?
3. Sube en `src/guilda-core/pyproject.toml` el mínimo de `keyring` a `>=26` y ejecuta
   `python tools/release/check_wheelhouse_lock.py`. Deshazlo.
4. Ejecuta `Update-GuildaWheelhouseLock.ps1 -WhatIf` y después de verdad. ¿Cambia algo? ¿Y con
   `-Upgrade`? Lee el diff: ¿qué paquetes cambiarían de versión?
5. Busca `pywin32` en el lock. ¿Qué paquete lo pide (comentario `# via`)? ¿Por qué no aparece
   `SecretStorage`?
6. Descarga un wheel con `pip download --no-deps keyring==25.7.0 -d tmp`, calcula su SHA-256 con
   `Get-FileHash` y búscalo en el lock.
7. Compara: en Debian, ¿qué fichero firmado contiene los hashes de todos los paquetes de un repositorio, y
   cómo llega `apt` a confiar en él?

## Anexo: bloquear NuGet (`packages.lock.json`)

Un `PackageReference` con versión exacta solo fija el paquete directo. Sus dependencias las elige el
restore, y pueden cambiar entre dos compilaciones. `RestorePackagesWithLockFile` escribe
`packages.lock.json` con cada paquete, directo o transitivo, y su hash de contenido. Con
`RestoreLockedMode` (activo en CI), el restore falla si algo no coincide. Es el mismo papel que
`package-lock.json` con `npm ci`, `Cargo.lock` con `--locked` o nuestro `requirements.txt` con
`--require-hashes`.

La trampa está en los *runtime identifiers*. El lock guarda una sección por runtime (`win-x64`…).
`dotnet publish -r win-x64` pasa ese runtime también a los proyectos referenciados, y si su lock no lo
tiene, el restore bloqueado falla con NU1004. Por eso todos los proyectos de una solución declaran los
mismos `RuntimeIdentifiers`. Además, la shell, que es autocontenida, tomaba el runtime del equipo
(`linux-x64` en Linux) cuando no se le daba ninguno. Ahora su valor por defecto es `win-x64`, y el lock
sale igual en cualquier sistema.

En Linux el equivalente más cercano son los `.lock` de cada ecosistema más los repositorios firmados de
la distribución (apt verifica la firma del índice y el hash de cada `.deb`).

### Ejercicios

1. Borra `src/guilda-ui/winui/src/Guilda.Ui.Client/packages.lock.json` y ejecuta la prueba Pester
   `NuGet lock files`. ¿Qué mensaje da? Restáuralo con `git checkout`.
2. En `src/guilda-privsvc`, ejecuta `CI=true dotnet restore -r win-arm64` sobre el proyecto del servicio.
   Explica el error NU1004 y por qué `-r` en `dotnet restore` no equivale a `-r` en `dotnet publish`.
3. Quita temporalmente el `RuntimeIdentifier` por defecto de `Guilda.Ui.Shell.csproj` y regenera su lock
   en Linux con `--force-evaluate`. ¿Qué sección nueva aparece? ¿Por qué rompería el job de Windows?
4. Compara un `contentHash` del lock con el SHA-512 (base64) del `.nupkg` en `~/.nuget/packages`.
   ¿Coinciden? ¿Qué protege exactamente ese hash?
