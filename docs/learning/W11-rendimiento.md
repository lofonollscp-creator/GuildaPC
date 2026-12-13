# W11 — Rendimiento: un Windows ágil sin trucos peligrosos

El objetivo era un Windows rápido para trabajar y con herramientas para sacar más de la máquina en
juegos. La parte difícil no fue escribir el código, sino decidir qué **no** hacer. Decisiones en
[ADR-0022](../decisions/0022-performance-and-roles.md); comprobaciones en
[el registro de verificación](../verification/2026-12-w11.md).

## Qué hay que entender

**Medir antes de tocar.** Casi todo lo que hace lento un PC normal se ve en cinco datos: cuánto tarda el
arranque, cuántas apps arrancan con la sesión, cuánta memoria queda libre, cuánto disco queda y si hay un
reinicio o actualizaciones pendientes. `guilda health` los lee y no cambia nada. En Linux harías
`systemd-analyze blame`, `free -h`, `df -h` y mirarías `/var/run/reboot-required`.

**Desactivar no es borrar.** Una app de inicio tiene una entrada en una clave `Run` (o un acceso directo en
la carpeta Inicio). Configuración no la borra para desactivarla: escribe un valor al lado, en
`StartupApproved`, con un byte que dice "apagada" y la fecha. GuildaOS hace lo mismo, guarda antes lo que
había, y `undo` lo vuelve a escribir byte a byte. Es como poner `Hidden=true` en un `.desktop` de
`~/.config/autostart` en vez de borrarlo.

**Un diario que el usuario puede escribir no es de fiar.** El diario está en `%LOCALAPPDATA%`, que el
usuario (o un programa suyo) puede editar. Por eso `undo` comprueba cada campo antes de usarlo: que la
ubicación sea una de las cinco conocidas, que la app siga existiendo, que no sea de Seguridad de Windows y
que el valor guardado tenga 12 bytes. Lo peor que puede hacer un diario manipulado es encender o apagar
una app que ya estaba en la lista.

**Lo documentado frente a lo que "todo el mundo hace".** Internet está lleno de valores del registro para
"más FPS". Muchos no están documentados, cambian entre versiones de Windows o no hacen nada. Regla de
GuildaOS: solo se escribe lo que Microsoft documenta (los valores de Windows Update para empresas, la
política del Sensor de almacenamiento, `powercfg /setactive`). Para lo demás, se abre la página de
Configuración que lo controla (`ms-settings:display-advancedgraphics`) y decides tú.

**El modo de energía no es el plan de energía.** Windows 11 tiene *planes* (Equilibrado, Alto
rendimiento…) y, encima del plan Equilibrado, un *modo* (el deslizador de Configuración > Energía).
`powercfg` cambia planes; el modo no tiene comando documentado. En muchos portátiles solo existe
Equilibrado, así que el modo juego a veces no puede cambiar nada, y lo dice.

**Cerrar no es matar.** `CloseMainWindow` es pedirle a la ventana que se cierre, como pulsar la X: la app
puede preguntar si guardar. `Stop-Process` es `kill -9`: se pierde lo no guardado. El modo juego solo
pide.

**Medir un juego: la media engaña.** 60 FPS de media puede ser fluido o tener tirones. Lo que notas son
los fotogramas lentos: el **1 % bajo** son los FPS del 1 % de fotogramas más lentos. PresentMon lee los
eventos ETW de cada fotograma (en Linux, MangoHud hace algo parecido). Para comparar, misma escena, misma
duración, y un cambio de menos del 3 % es ruido.

**La seguridad también cuesta rendimiento, y aun así no se toca.** VBS e Integridad de memoria aíslan el
núcleo con el hipervisor. En algunos juegos cuestan unos pocos FPS. GuildaOS lo explica, pero no lo
desactiva: es una decisión que tiene que tomar la persona, sabiendo lo que pierde.

**Aplazar no es bloquear.** Windows Update para empresas retrasa las *versiones* nuevas de Windows 30
días, para que lleguen con los primeros fallos corregidos. Las actualizaciones de seguridad no esperan.
Es la idea de quedarse en una LTS.

## Ejercicios

1. En la VM, como administrador, ejecuta `guilda health`. Luego busca tú el mismo dato en el Visor de
   eventos: *Registros de aplicaciones y servicios > Microsoft > Windows > Diagnostics-Performance >
   Operativo*, evento 100. ¿Coinciden los segundos?
2. Desactiva una app con `guilda startup disable`. Abre `regedit` en
   `HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run` y mira el valor. ¿Qué
   vale el primer byte? Actívala en Configuración y vuelve a mirar. Deshazlo todo con `guilda startup
   undo`.
3. Edita `startup-journal.json` y cambia la ubicación a `Services`. ¿Qué dice `guilda startup undo`?
   ¿Por qué es importante que falle?
4. `powercfg /list` en la VM y en tu portátil. ¿Tiene tu portátil el plan Alto rendimiento? ¿Qué hace
   entonces `guilda gamemode on`?
5. Con un juego (o una demo 3D), mide 30 s con `guilda bench`, activa el modo juego y vuelve a medir. ¿El
   cambio es mayor que el ruido? Abre el CSV y calcula tú la media de `FrameTime`.
6. Aplica el perfil `business` en la VM con `-WhatIf` y luego de verdad. Abre Configuración > Windows
   Update > Opciones avanzadas. ¿Qué dice ahora y por qué?
7. Exporta las apps de tu PC con `Export-GuildaMachineProfile.ps1 -WhatIf`. ¿Cuáles no salen y por qué
   (Store, instaladas a mano, ya incluidas en el perfil base)?
8. Piensa en un "truco" de rendimiento que hayas visto en internet. Busca si Microsoft lo documenta. Si no
   lo documenta, ¿qué riesgo tendría aplicarlo en 50 PCs de una empresa?

## Windows frente a Linux

Ver [la tabla](windows-vs-linux.md), filas W11.
