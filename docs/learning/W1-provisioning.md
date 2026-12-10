# Nota de aprendizaje — W1: provisioning de la capa base

## Qué hemos hecho

- Un **motor de provisioning** propio ([ADR-0009](../decisions/0009-provisioning-engine-and-profile-format.md))
  que lee un perfil declarativo, compara el estado actual con el deseado, guarda el anterior en un
  diario y solo cambia lo necesario. Una segunda ejecución no hace nada: es idempotente.
- El perfil **`base`**: privacidad, Copilot y Recall fuera, Explorador, tema, Windows Update, idiomas y branding.
- El generador de **`autounattend.xml`** para instalaciones desatendidas.

## Qué cambia en el sistema (y su equivalente en Linux)

| Paso | Windows | Linux | Concepto |
|---|---|---|---|
| Directivas | `HKLM\SOFTWARE\Policies\...` (lo que escribe `gpedit.msc`) | `/etc/<app>/policies`, polkit, dconf locks | Una *política* manda sobre la preferencia del usuario, que no la puede cambiar desde la interfaz |
| Preferencias de usuario | `HKCU\...` en `NTUSER.DAT` | dotfiles en `~/.config` | Cada usuario tiene su colmena, que se carga al iniciar sesión |
| Usuarios nuevos | `C:\Users\Default\NTUSER.DAT` (montado con `reg load HKU\GuildaDefaultUser`) | `/etc/skel` | Plantilla que se copia al crear una cuenta |
| Apps del sistema | `Remove-AppxProvisionedPackage` / `Remove-AppxPackage` | `apt remove` | Appx *aprovisionado* = se instala en cada cuenta nueva |
| Componentes | `Disable-WindowsOptionalFeature` (DISM) | metapaquetes | Características que forman parte de la imagen |
| Idiomas | `Install-Language` (descarga de Windows Update) | `apt install language-pack-xx`, `localectl` | — |
| Deshacer | Diario propio + `reg export` + punto de restauración | snapper sobre btrfs | Windows no tiene snapshots instantáneos del sistema; por eso guardamos el estado anterior de cada valor |
| Instalación desatendida | `autounattend.xml` (pasadas windowsPE → specialize → oobeSystem) | preseed / autoinstall (cloud-init) de Ubuntu | Respuestas al instalador escritas de antemano |

## Cosas que hemos aprendido verificando

- **Las ediciones importan**: `DisableWindowsConsumerFeatures` y la imagen de la pantalla de bloqueo
  por política solo funcionan en Enterprise/Education. En Pro hay que conformarse con los ajustes de
  usuario o usar MDM. El motor los marca como `Skipped` en lugar de fingir que funcionan.
- **Copilot**: desde abril de 2026 existe la política oficial *Remove Microsoft Copilot app* (de
  usuario), pero solo desinstala la app si lleva 28 días sin usarse. Por eso además se quita el Appx.
- **Recall**: `AllowRecallEnablement=0` retira el componente y `DisableAIDataAnalysis=1` impide las
  capturas y borra las existentes.
- **Contraseñas en `autounattend.xml`**: `PlainText=false` solo codifica en Base64; no es cifrado.

## Ejercicios

1. En la VM limpia ejecuta `-WhatIf`, aplica, y vuelve a lanzar `-WhatIf`. ¿Cuántos `WouldChange` hay
   cada vez? Toma métricas `w1-base` y compáralas con `w0-clean` usando `Compare-GuildaMetrics.ps1 -AsMarkdown`.
2. Abre `gpedit.msc` > Configuración del equipo > Plantillas administrativas > Componentes de Windows >
   Recopilación de datos. ¿Ves la política «Permitir datos de diagnóstico» como configurada? ¿Por qué
   aparece ahí si solo hemos escrito en el registro?
3. Crea un usuario nuevo (`New-LocalUser`) e inicia sesión con él. ¿Tiene el fondo y el modo oscuro?
   ¿De dónde los ha sacado? Compáralo con `/etc/skel`.
4. Ejecuta `-Undo` y comprueba qué vuelve a su estado anterior y qué no (Appx). ¿Por qué quitar una
   app aprovisionada no se puede deshacer desde el diario, y cómo lo resuelve `apt` en Linux?
5. Abre `out\autounattend.xml`, decodifica el Base64 de la contraseña con
   `[Text.Encoding]::Unicode.GetString([Convert]::FromBase64String('<valor>'))` y explica por qué hay
   que borrar el fichero después de instalar.
