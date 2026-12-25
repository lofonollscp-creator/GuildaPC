# Publicar una versión de GuildaOS (mantenimiento, W10)

Esta guía es para quien publica GuildaOS. Para instalarlo o actualizarlo, consulta
[instalar-y-actualizar.md](instalar-y-actualizar.md). El diseño está en
[ADR-0019](../../decisions/0019-release.md).

## 1. Preparar la versión

1. Elige la versión: `MAYOR.MENOR.PARCHE`, o una preliminar como `1.0.0-rc.2`.
2. Escríbela en todos los ficheros de paquete:

   ```powershell
   Import-Module ./tools/release/Guilda.Release.psm1
   Set-GuildaVersion -Version 1.0.0-rc.2 -WhatIf   # lista los ficheros que cambiaría
   Set-GuildaVersion -Version 1.0.0-rc.2
   ```

   Actualiza `VERSION`, los ficheros de Python, Rust, npm, Tauri, .NET y PowerShell y los ficheros de
   bloqueo, cada uno en su formato.
3. En `CHANGELOG.md`, pasa lo de `Unreleased` a `## [1.0.0-rc.2] - <fecha>`. La compilación rechaza una
   versión sin sección en el registro de cambios, porque esa sección son las notas de la versión.
4. Si quieres dependencias de Python más nuevas en esta versión, ejecuta
   `pwsh tools/release/Update-GuildaWheelhouseLock.ps1 -Upgrade` y revisa el diff
   ([ADR-0020](../../decisions/0020-supply-chain.md)). Integra las pull requests de Dependabot que quieras.
5. Ejecuta `pwsh ./build.ps1`, haz commit y push, y espera a que CI pase.

## 2. Probar el paquete en local (Windows)

```powershell
./tools/release/Build-GuildaRelease.ps1 -Out out/release            # componentes, preparación y cierre
```

Necesita el SDK de .NET 10, Node 22, Rust y el Python de la versión objetivo. El resultado queda en
`out/release`: el zip, `SHA256SUMS` y `release-notes.md`. Instálalo en la VM con
`Install-GuildaOS.ps1 -WhatIf` y después de verdad.

## 3. Etiquetar: CI crea un borrador

```powershell
git tag v1.0.0-rc.2
git push origin v1.0.0-rc.2
```

El flujo **release** (`.github/workflows/release.yml`):

1. comprueba que la etiqueta coincide con `VERSION`;
2. ejecuta todas las pruebas;
3. compila y prepara el paquete;
4. lo firma, si la firma está configurada (apartado 4);
5. escribe el manifiesto, el zip y `SHA256SUMS`;
6. genera un SBOM CycloneDX;
7. atesta el zip y el SBOM;
8. crea un **borrador** de versión en GitHub con el zip, `SHA256SUMS` y el SBOM.

Todavía no se publica nada. Abre el borrador, revisa las notas y los ficheros, prueba el zip en la VM y
pulsa **Publish**. Una versión con etiqueta (`-rc.N`) se marca como preliminar.

También puedes lanzar el flujo a mano ("Run workflow"). Entonces compila el paquete y lo sube como
artefacto del flujo, sin crear versión.

**Sin subir tú la etiqueta.** Las sesiones de la IA trabajan en ramas `claude/**` y no pueden subir
etiquetas. Cuando una de ellas sube un cambio de versión (un cambio en `VERSION`, o en el propio flujo), el flujo compila y prueba
como arriba, crea la etiqueta `vVERSION` en ese commit con su propio token y deja el mismo borrador. Una
etiqueta que ya existe nunca se mueve (el flujo falla) y una versión que ya existe no se toca. Tú sigues
revisando el borrador y pulsando **Publish**.

Recomendado, una sola vez: en **Settings → Environments → release**, añádete como revisor obligatorio y
limita el entorno a las etiquetas `v*` y las ramas `claude/**`. Así cada publicación espera tu aprobación.

## 4. Firma de código con Azure Artifact Signing (una vez)

El flujo puede firmar los binarios y scripts propios de GuildaOS con
[Azure Artifact Signing](https://learn.microsoft.com/azure/artifact-signing/). Está desactivado hasta que lo
configures. Estos pasos piden tu identidad y tus datos de pago, así que los haces tú, no la automatización.

Datos comprobados el 2026-12-10 ([registro de verificación](../../verification/2026-12-w10.md)):

- **Quién puede darse de alta.** Para certificados Public Trust, organizaciones de la UE (y de EE. UU.,
  Canadá, Reino Unido y otros países de la lista). Particulares, solo en EE. UU. y Canadá.
- **Suscripción.** Hace falta una suscripción de Azure de pago por uso o Enterprise Agreement.
- **Validación.** La validación de identidad tarda de 1 a 30 días hábiles.
- **Sin certificados EV.** La reputación de SmartScreen se gana fichero a fichero.
- **Precio.** Consúltalo en la página de precios de Azure antes de empezar; aquí no se pudo comprobar.

Pasos en el portal de Azure. Los menús y los nombres de los roles pueden cambiar; si no coinciden, sigue el
[inicio rápido](https://learn.microsoft.com/azure/artifact-signing/quickstart).

1. En tu suscripción, **registra el proveedor de recursos** `Microsoft.CodeSigning`.
2. **Crea una cuenta de Artifact Signing**. La región fija el endpoint, por ejemplo
   `https://weu.codesigning.azure.net` para Europa Occidental.
3. Asígnate el rol **Identity Verifier** en la cuenta y envía una **validación de identidad** de tipo
   **Public Trust** como organización. Espera a que la aprueben.
4. **Crea un perfil de certificado** de tipo Public Trust con la identidad validada.
5. Crea un **registro de aplicación** en Microsoft Entra ID, sin secreto de cliente. Añádele una
   **credencial federada** para GitHub Actions:
   - organización `lofonollscp-creator`, repositorio `GuildaPC`;
   - tipo de entidad **Environment**, nombre `release`.

   Así solo el trabajo `release` puede iniciar sesión, y nunca se guarda una contraseña.
6. En el perfil de certificado, da a esa aplicación el rol **Certificate Profile Signer**.
7. En GitHub, **Settings → Secrets and variables → Actions → Variables**, añade:

   | Variable | Valor |
   |---|---|
   | `AZURE_CLIENT_ID` | el ID de cliente del registro de aplicación |
   | `AZURE_TENANT_ID` | el ID de tu inquilino |
   | `AZURE_SUBSCRIPTION_ID` | el ID de la suscripción |
   | `ARTIFACT_SIGNING_ENDPOINT` | el endpoint del paso 2 |
   | `ARTIFACT_SIGNING_ACCOUNT` | el nombre de la cuenta |
   | `ARTIFACT_SIGNING_PROFILE` | el nombre del perfil de certificado |
   | `GUILDA_SIGNING` | `true` |

   Son identificadores, no secretos: la confianza la da la credencial federada.

A partir de ahí, la siguiente etiqueta sale firmada y con sello de tiempo. El flujo comprueba cada firma
antes de crear el zip.

Cuando hay una versión firmada instalada, el instalador solo acepta actualizaciones del mismo editor. Con
las versiones firmadas, el menú del Explorador ya puede entrar en el paquete (ADR-0015, ADR-0019).

## 5. Después de publicar

- Comprueba que `guilda update --check`, en una VM con la versión anterior, ofrece la nueva.
- Abre una sección `## [Unreleased]` nueva en `CHANGELOG.md`.
