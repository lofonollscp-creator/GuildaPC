# W12 — Herramientas del PC: proteger, copiar, avisar, medir

W11 hizo el PC más ágil. W12 lo hace más seguro y más fácil de cuidar, sobre todo en una oficina pequeña.
Decisiones en [ADR-0023](../decisions/0023-pc-tools.md); comprobaciones en
[el registro de verificación](../verification/2026-12-w12.md).

## Qué hay que entender

**Una auditoría que puede cambiar cosas no es una auditoría.** `guilda security` solo lee. Un test de
Pester recorre el módulo y falla si aparece cualquier comando `Set-`, `New-`, `Remove-`, `Enable-`,
`Disable-`... El consejo siempre va en una dirección: cómo *encender* una protección. Si un dato solo se
ve como administrador (BitLocker, TPM, Arranque seguro), lo dice: "Info: solo visible como
administrador" es honesto; "Warn: BitLocker apagado" sería mentira.

**Copiar no es sincronizar.** `robocopy /MIR` (o `rsync --delete`) deja el destino igual que el origen:
si borras un archivo, desaparece también de la copia. Una copia de seguridad tiene que *sobrevivir* a
tus errores, así que GuildaOS usa `/E` sin borrar nunca. Después pasa `robocopy /L`, que solo lista: si
aún hay archivos por copiar, la copia no está completa. Los códigos de salida de robocopy son bits: 1 =
copió algo, 2 = hay extras en el destino, 8 o más = fallo. Un 1 no es un error.

**Restaurar sin sobrescribir.** `/XC /XN /XO` excluyen los archivos que ya existen en el destino, sean
más nuevos, más viejos o del mismo día con otro tamaño. Así una restauración solo *añade* lo que falta.

**Una tarea en segundo plano no puede pedir permiso.** El plan era actualizar apps cada semana. Pero muchos
instaladores piden UAC, y una tarea sin nadie delante no puede responder. Hacerla elevada sería instalar
software sin que nadie mire. Solución: la tarea solo *avisa*, y actualizas tú.

**El HTML que abres de una carpeta compartida es código de otros.** Cualquiera que escriba en la carpeta
puede dejar un "informe" con `<script>`. Por eso todo se codifica con `HtmlEncode`, las clases CSS salen
de una tabla fija y la página lleva una CSP que no deja ejecutar scripts. Es la misma idea que escapar
la salida en una web.

**DNS cifrado sin vuelta atrás silenciosa.** Con DoH, la consulta va por HTTPS. Windows puede "volver a
UDP" si falla: cómodo, pero un atacante que bloquee el HTTPS te devuelve al DNS en claro sin que lo notes.
GuildaOS pone `AllowFallbackToUdp = $false`. Y guarda en un diario cómo estaba la red *la primera vez*,
para que `reset` vuelva ahí aunque hayas cambiado de proveedor dos veces.

**El jitter importa más que el ping.** 40 ms estables se juegan bien; 20 ms que saltan a 90 no. El jitter
de GuildaOS es la media de la diferencia entre respuestas seguidas.

**Cuánto cabe en tu GPU.** Un modelo de 8 000 millones de parámetros a 4 bits ocupa unos 5 GB, más el
contexto. La regla de GuildaOS (0,6 GB por cada mil millones, más 1 GB de margen) es tosca a propósito:
mejor quedarse corto que ver el modelo saltar a la CPU.

**La lógica fuera de la ventana.** El panel del PC es una ventana WinUI que solo dibuja. Todo lo demás
está en `PerformanceViewModel`, en una librería sin dependencias de Windows, y se prueba en Linux con un
`IPerformanceRunner` falso. Es el patrón MVVM del W6.

## Windows frente a Linux

Las filas nuevas están en [windows-vs-linux.md](windows-vs-linux.md): auditoría (`lynis`), copia sin
borrar (`rsync` sin `--delete`), retener versiones (`apt-mark hold`), tareas de usuario (`systemd --user`),
notificaciones (`notify-send`) y DNS cifrado (`systemd-resolved`).

## Ejercicios

1. En la VM, ejecuta `guilda security` como usuario normal y como administrador. ¿Qué líneas cambian de
   `Info` a `Ok` o `Warn`? ¿Por qué?
2. Configura una copia a un segundo disco de la VM. Borra un archivo de Documentos y vuelve a hacer la copia.
   Comprueba que sigue en el destino. ¿Qué pasaría con `/MIR`?
3. Abre un archivo de Documentos para que esté bloqueado (por ejemplo, un `.docx` en Word) y haz la copia.
   ¿Qué estado sale? Lee el log en `backup-logs`.
4. Copia un informe JSON a una carpeta, edítalo y pon `<script>alert(1)</script>` como nombre del PC.
   Genera `fleet.html` y ábrelo. ¿Qué ves? Busca la etiqueta `Content-Security-Policy` en el código.
5. Ejecuta `guilda net ping` por Wi-Fi y por cable (o con y sin una descarga grande a la vez). Compara el
   jitter.
6. Como administrador: `guilda net dns --provider quad9`, mira Configuración > Red, luego
   `guilda net dns --provider cloudflare` y `--provider reset`. ¿Vuelve a DHCP? Abre `dns-journal.json`:
   ¿qué guarda?
7. Lee `Get-GuildaAiModelAdvice`. ¿Qué modelo te recomendaría con 6 GB de VRAM? ¿Y con 32 GB de RAM y sin
   tarjeta? Compruébalo con un test de Pester.
8. Escribe un test xUnit nuevo para `PerformanceViewModel` que compruebe que una entrada de inicio con un
   salto de línea en la ubicación no llega nunca a pwsh.
