# Nota de aprendizaje — W2: software

## Qué hemos hecho

- El motor de W1 ahora instala software ([ADR-0010](../decisions/0010-software-installation.md)):
  paquetes de **winget**, **Microsoft 365 Apps** con la Office Deployment Tool y distribuciones **WSL**,
  todo con diario y `-Undo`.
- Perfiles `essentials`, `web`, `office`, `dev` y `full`, con paquetes opcionales (`-IncludeOptional`).
- Políticas de privacidad para Brave, Chrome, Firefox, VS Code y Office.

## Windows frente a Linux

| Paso | Windows | Linux | Concepto |
|---|---|---|---|
| Gestor de paquetes | `winget` (manifiestos YAML con URL + SHA-256 del instalador del fabricante) | `apt` (paquetes firmados por la distribución) | En winget el repositorio solo describe instaladores ajenos; en apt la distribución recompila y firma |
| Formatos | MSI, MSIX, EXE (Inno, NSIS...), cada uno con sus argumentos silenciosos | `.deb` | winget traduce "silencioso" a los argumentos de cada tipo |
| Ámbito | Máquina (`Program Files`) o usuario (`%LOCALAPPDATA%`) | sistema (`/usr`) o usuario (`~/.local`) | Un instalador por usuario solo existe en la cuenta que lo ejecutó |
| Políticas de apps | `HKLM\SOFTWARE\Policies\<fabricante>\<app>` | `/etc/<app>/policies/*.json` | Chromium, Firefox y VS Code leen ambas |
| Suites ofimáticas | Click-to-Run (Office se actualiza solo desde su CDN) | paquetes normales | Office no pasa por winget para actualizarse |
| Linux dentro | WSL2: VM ligera con kernel real | — | Una distro WSL es un disco virtual (`ext4.vhdx`) |

## Cosas que hemos aprendido verificando

- **Las políticas mandan**: un ajuste fijado en `Policies` aparece en gris en la app. Es la forma
  soportada de "bloquear" una preferencia, igual que en W1.
- **Firmar no es lo mismo que fijar un hash**: el `setup.exe` de Office cambia sin aviso, así que
  no se puede fijar su SHA-256; se exige la firma Authenticode de Microsoft.
- **Deshacer tiene límites honestos**: desinstalar una app es reversible; borrar una distro WSL no,
  porque contiene tus datos. El motor lo dice en lugar de hacerlo.

## Ejercicios

1. Ejecuta `winget show --id Brave.Brave` y busca el `InstallerSha256`. Descarga el instalador a
   mano, calcula `Get-FileHash` y compáralo. ¿Qué pasa si no coinciden? Compáralo con `apt-get` y `Release.gpg`.
2. Abre `chrome://policy` y `brave://policy`. Cambia a mano `MetricsReportingEnabled` a `1` en el
   registro, pulsa "Volver a cargar políticas" y observa. Después reaplica el perfil `web`: ¿qué
   informa el motor?
3. En VS Code abre Configuración y busca `telemetry`. ¿Por qué no puedes cambiarlo? Mira
   `HKLM\SOFTWARE\Policies\Microsoft\VSCode` y el equivalente `/etc/vscode/policy.json` en Linux.
4. Abre `%ProgramData%\GuildaOS\office\configuration.xml`. Quita `Teams` de `ExcludeApp`, ejecuta
   `setup.exe /configure` con ese archivo en la VM y observa qué cambia. Después vuelve atrás.
5. Ejecuta `wsl -l -v` y localiza el `ext4.vhdx` de Ubuntu. ¿Por qué `-Undo` no lo borra?
6. Exporta `dev` con `tools/software/Export-GuildaDscConfiguration.ps1` y compara el YAML con el
   perfil `.psd1`. ¿Qué se pierde (políticas, WSL, deshacer)?
