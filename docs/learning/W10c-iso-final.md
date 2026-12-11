# W10c — La ISO final: la release dentro de la imagen

Hasta ahora había dos piezas por separado: la ISO del builder (Windows más la capa de aprovisionamiento)
y el bundle de la release (GuildaOS en sí), que se instalaba a mano. La ISO final las junta. El builder
mete el zip de la release ya verificado en la imagen, y el primer inicio de sesión lo instala.
Decisiones en [ADR-0021](../decisions/0021-release-in-iso.md).

## Qué hay que entender

**Verificar antes de confiar, y verificar con tu propio código.** La etapa 01 comprueba el zip contra
`SHA256SUMS` y cada archivo contra `manifest.json`. Usa el `Test-GuildaBundle` *del repositorio*, no la
copia que trae el bundle: si alguien cambiara el bundle, también podría cambiar su comprobador. Es lo
mismo que hace `apt`, que verifica con las claves que ya tienes y no con las que trae el paquete.

**Zip slip.** Una entrada de zip llamada `../../Windows/System32/x.dll` puede escribir fuera de la
carpeta de destino si se desempaqueta sin mirar. `Expand-GuildaReleaseBundle` resuelve cada ruta y
rechaza las que salen de la carpeta. En Linux, `tar` hace lo mismo por defecto: quita las `/` iniciales y
no sigue los `..`.

**El orden del primer inicio importa.** Los *FirstLogonCommands* se ejecutan una sola vez y con privilegios
de administrador. Corrección del 2026-12-11: según Microsoft, ya **no** esperan unos a otros, así que
ahora un único comando lanza `setup\firstlogon.cmd`, que hace los pasos en orden (ver
[W10d](W10d-compatibilidad.md)). GuildaOS se instala antes que el perfil porque no necesita red.
Así, si el perfil `full` falla sin red, el PC no se queda sin GuildaOS. El equivalente en Linux sería
`cloud-init`: `runcmd` en orden, en el primer arranque.

**`-File` frente a `-Command`.** `pwsh -File script.ps1 -Component A,B` pasa `"A,B"` como **un** texto,
y `ValidateSet` lo rechaza. Con `-Command "& 'script.ps1' -Component A,B"`, PowerShell interpreta la
coma y construye un array. En bash, el problema equivalente es que las comillas decidan si un valor
es un argumento o varios.

**Firmas de terceros.** El MSI de PowerShell se acepta si lo firma Microsoft con una raíz fijada. Para el
instalador de Python se exige una firma válida (Windows decide la confianza) y además que la
organización del certificado sea exactamente *Python Software Foundation*. El campo O= se lee del nombre
ya interpretado, nunca buscando un texto dentro del sujeto.

## Ejercicios

1. Ejecuta las pruebas del builder:
   `pwsh -c "Invoke-Pester tests/unit/builder -Output Detailed"`. Busca la que añade una línea a
   `Install-GuildaOS.ps1` entre las etapas 05 y 06. ¿Qué amenaza simula y qué mensaje da?
2. Llama a `Get-GuildaFirstLogonCommand -ProfileName full -BundleComponent Runtime -PythonInstaller
   python-3.14.2-amd64.exe -Member "a'b"`. ¿Por qué falla? ¿Qué pasaría en `autounattend.xml` si no
   fallara?
3. Crea un zip con una entrada `../fuera.txt` (mira la prueba *zip entry that escapes*) y desempaquétalo
   con `Expand-Archive` y con `Expand-GuildaReleaseBundle`. Compara los resultados.
4. Lee la sección "The full installer (deprecated)" de la documentación de Python para Windows. ¿Hasta qué
   versión se publicará? ¿Qué habría que cambiar en el builder para usar el gestor de instalación?
5. En la VM con `-NestedVirtualization`, ejecuta `Get-ComputerInfo -Property HyperV*`. Repite sin la
   opción: ¿qué cambia y por qué WSL2 la necesita?
