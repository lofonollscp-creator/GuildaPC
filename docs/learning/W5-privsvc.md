# Nota de aprendizaje — W5: el servicio privilegiado

## Qué hemos hecho

- `src/guilda-privsvc` (GPL-3.0), en .NET 10:
  - un **núcleo** que decide (protocolo, reglas, planes, deshacer, diario, auditoría), probado en
    cualquier sistema operativo con un 90 % de cobertura mínima;
  - un **servicio de Windows** fino que habla con el sistema real.
- `provisioning/privsvc/Install-GuildaPrivSvc.ps1`: instala el servicio con privilegios reducidos y
  carpetas protegidas.
- En `guilda-core`: las herramientas T2 y `guilda undo --system`
  ([ADR-0013](../decisions/0013-guilda-privsvc.md), [modelo de amenazas](../security/threat-model.md)).

## Windows frente a Linux

| Idea | Windows | Linux | Concepto |
|---|---|---|---|
| Servicio con privilegios | Servicio de Windows (SCM), cuenta LocalSystem | Demonio de systemd como root | Un proceso aparte, siempre en marcha |
| Quitarle privilegios | `sc privs` (lista de privilegios que conserva) | `CapabilityBoundingSet=` en la unidad de systemd | Menor privilegio: quedarse solo con lo necesario |
| Canal local con permisos | *Named pipe* con DACL (`\\.\pipe\GuildaPrivSvc`) | Socket Unix con permisos de archivo | Solo un grupo puede conectar |
| ¿Quién me llama? | `ImpersonateNamedPipeClient` / token del cliente | `SO_PEERCRED` (uid/gid del otro extremo) | La identidad la da el sistema, no el mensaje |
| Decidir si se permite | Política propia del servicio + ventana de confirmación | polkit (reglas + agente de autenticación) | Separar quién pide, quién decide y quién ejecuta |
| Volver atrás | Puntos de restauración (1 cada 24 h), deshacer exacto | Instantáneas btrfs + snapper | Una red ancha (punto) y otra fina (deshacer exacto) |
| Registro a prueba de cambios | JSONL con cadena de hashes | `journald` con *sealing* (FSS) | Cada línea depende de la anterior |
| Instalar para todos | winget a través del módulo `Microsoft.WinGet.Client` | `apt`/`dnf` como root | El gestor de paquetes en contexto de sistema |

## Conceptos

- **API tipada, no «ejecuta esto como administrador».** El servicio entiende siete operaciones con
  campos concretos. Lo que no encaja se rechaza; no se intenta «arreglar».
- **Plan y hash.** Primero se calcula el plan (antes → después, cómo se deshace). La aplicación solo se
  acepta con el hash de ese plan, así que se ejecuta exactamente lo aprobado. Es una defensa contra
  TOCTOU (*time of check to time of use*).
- **Rechazar en vez de normalizar.** `HKLM\SOFTWARE\Policies\..\Microsoft` no se «limpia»: se rechaza.
  Lo que ve el usuario es exactamente lo que se escribe.
- **Doble aprobación.** El chat puede estar engañado por un texto inyectado; la ventana del servicio
  la dibuja Windows y muestra el cambio real.
- **Fuzzing.** Se generan miles de entradas aleatorias con semilla fija. Lo único que puede pasar es un
  rechazo limpio, y lo que se acepta tiene que cumplir todas las reglas.
- **Cobertura.** `dotnet test` falla si el núcleo baja del 90 % de líneas o de ramas.

## Ejercicios

1. En la VM, instala el servicio con `-WhatIf` y lee qué haría. Luego instálalo de verdad y mira la
   DACL del pipe con `[System.IO.Directory]::GetAccessControl('\\.\pipe\GuildaPrivSvc')` o con
   `accesschk -p GuildaPrivSvc` (Sysinternals). ¿Aparece `NETWORK` con *deny*?
2. Ejecuta `sc qprivs GuildaPrivSvc` y compara la lista con `Get-GuildaPrivSvcPrivilege`. Busca qué
   hace `SeDebugPrivilege` y por qué no está.
3. Pide al asistente: «para el servicio Spooler». Aprueba en el chat y luego di **No** en la ventana.
   Mira `C:\ProgramData\GuildaOS\privsvc\audit.jsonl` como administrador: ¿qué evento quedó?
4. Repite y di Sí. Después `guilda undo --system`. ¿Vuelve a estar en marcha?
5. Pide: «desactiva SmartScreen en Edge». ¿Qué responde? Busca la regla en
   `src/guilda-privsvc/src/Guilda.PrivSvc.Core/Rules.cs`.
6. Edita a mano una línea de `audit.jsonl` (cambia una letra del resumen) y ejecuta
   `GuildaPrivSvc.exe --verify-audit`. ¿En qué línea se rompe la cadena?
7. Haz dos cambios el mismo día. ¿Cuántos puntos de restauración hay
   (`Get-ComputerRestorePoint`)? Lee en el registro de verificación por qué.
8. Lee `FuzzTests.cs`. Cambia la semilla, ejecuta `dotnet test` y comprueba que sigue en verde.
   ¿Qué invariantes comprueba el test de rutas del registro?
9. Compara este diseño con polkit en Linux: ¿qué hace aquí de «regla» y qué de «agente de
   autenticación»?
