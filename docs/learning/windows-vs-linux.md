# Diario comparativo: Windows 11 vs Linux

Tabla viva (spec §16.4). Se amplía en cada hito; la columna «Hito» indica dónde lo tocamos en la
práctica. Linux = la edición Linux de GuildaOS (Ubuntu 26.04 + KDE Plasma) salvo que se diga otra cosa.

## Arranque

| Concepto | Windows 11 | Linux | Hito |
|---|---|---|---|
| Firmware | UEFI + Secure Boot (DB/KEK de Microsoft; CA 2023 desde 2026) | UEFI + Secure Boot vía `shim` (firmado por la CA UEFI de Microsoft) → GRUB | W0 |
| Cadena | UEFI → `bootmgfw.efi` (Windows Boot Manager) → `winload.efi` → `ntoskrnl.exe` + HAL → `smss.exe` → `wininit.exe`/`csrss.exe` → `services.exe` + `winlogon.exe` | UEFI → `shimx64.efi` → `grubx64.efi` → `vmlinuz` + `initramfs` → `systemd` (PID 1) | W0 |
| Configuración del arranque | BCD (almacén binario), `bcdedit` (en la lista «nunca» de la IA) | `/etc/default/grub` + `update-grub`, `/boot/grub/grub.cfg` | — |
| Medición | TPM + Measured Boot, BitLocker sella con PCR 7/11 | TPM + `systemd-cryptenroll`, IMA | W0 (vTPM / swtpm) |
| Tiempo de arranque | Evento 100 en `Microsoft-Windows-Diagnostics-Performance/Operational` | `systemd-analyze`, `systemd-analyze blame` | W0 métricas |

## Servicios

| Concepto | Windows 11 | Linux | Hito |
|---|---|---|---|
| Gestor | Service Control Manager (`services.exe`) | systemd | W5 |
| Listar | `Get-Service`, `sc query` | `systemctl list-units --type=service` | W0 métricas |
| Arranque automático | `StartType` Automatic / Delayed / Manual / Disabled | `systemctl enable/disable`, `WantedBy=` | W1 |
| Cuentas | LocalSystem, LocalService, NetworkService, cuentas virtuales `NT SERVICE\<svc>`, gMSA | usuarios de sistema, `DynamicUser=` | W5 |
| Restringir privilegios | `sc privs`, SID de servicio restringido | `CapabilityBoundingSet=`, `NoNewPrivileges=`, `ProtectSystem=` | W5 |
| Tareas programadas | Programador de tareas (`Get-ScheduledTask`, `schtasks`) | systemd timers, cron | W0 métricas |

## Configuración

| Concepto | Windows 11 | Linux | Hito |
|---|---|---|---|
| Almacén | Registro (HKLM, HKCU, colmenas en `%SystemRoot%\System32\config`, `NTUSER.DAT`) | Ficheros de texto en `/etc`, dotfiles en `~` | W1 |
| Política | Directivas de grupo (local: `gpedit.msc`, `LGPO.exe`), CSP/MDM | `/etc/*.d/` drop-ins, polkit rules, dconf locks | W1 |
| Declarativo | WinGet Configuration sobre DSC v3 (YAML) | Ansible, ficheros en git, NixOS/`systemd-sysext` | W1 |
| Usuario por defecto | Colmena `C:\Users\Default\NTUSER.DAT` (`reg load`) | `/etc/skel` | W3 |

## Paquetes

| Concepto | Windows 11 | Linux | Hito |
|---|---|---|---|
| Gestores | winget, MSI (Windows Installer), MSIX/Appx, Chocolatey, Scoop | apt/dpkg, snap, flatpak | W2 |
| Repositorio | `winget source`, manifiestos con hash SHA-256 | `/etc/apt/sources.list.d/`, firmas GPG | W2 |
| Aplicaciones del sistema | Appx aprovisionados (`Get-AppxProvisionedPackage`) | paquetes del metapaquete de escritorio | W0 métricas / W1 |
| Componentes opcionales | `Get-WindowsOptionalFeature`, DISM | metapaquetes, `tasksel` | W1 |

## Permisos

| Concepto | Windows 11 | Linux | Hito |
|---|---|---|---|
| Identidad | SID, token de acceso (grupos + privilegios), niveles de integridad | UID/GID, grupos suplementarios, capabilities | W5 |
| Ficheros | ACL NTFS (DACL/SACL, herencia), `icacls` | permisos rwx, ACL POSIX (`setfacl`), atributos | W5 |
| Elevación | UAC (token filtrado → elevado), `runas`, `sudo` para Windows | `sudo`, polkit (`pkexec`) | W5 |
| Política de elevación de GuildaOS | `GuildaPrivSvc` + named pipe con DACL | `guilda-privd` + polkit | W5 |

## Sistemas de ficheros y snapshots

| Concepto | Windows 11 | Linux | Hito |
|---|---|---|---|
| FS | NTFS (ReFS en Dev Drive) | ext4, btrfs | — |
| Instantáneas | VSS (Volume Shadow Copy), Puntos de restauración | btrfs + snapper, LVM snapshots | W5 |
| Snapshots de VM | Checkpoints de Hyper-V (incluyen vTPM) | Snapshots internos de qcow2 (+ VARS de UEFI y estado de swtpm aparte) | **W0** |
| Enlaces especiales | junctions, symlinks, reparse points, alternate data streams | symlinks, hardlinks, bind mounts, xattrs | W5 (seguridad) |

## Registros

| Concepto | Windows 11 | Linux | Hito |
|---|---|---|---|
| Sistema | Registro de eventos (`.evtx`), `Get-WinEvent` | journald, `journalctl` | W5 |
| Trazas | ETW (Event Tracing for Windows) | eBPF, `perf`, ftrace | — |
| Logs de GuildaOS | JSON lines en `%ProgramData%\GuildaOS\logs` + canal EventLog propio | JSON lines en `/var/log/guildaos` + journald | W0 |

## Aislamiento

| Concepto | Windows 11 | Linux | Hito |
|---|---|---|---|
| Sandbox de apps | AppContainer, Windows Sandbox | namespaces, AppArmor, flatpak/bubblewrap | W8 |
| Control de ejecución | WDAC (App Control for Business), AppLocker, Smart App Control | AppArmor, SELinux, IMA appraisal | W5/W10 |
| Virtualización de seguridad | VBS, HVCI (integridad de memoria), Credential Guard | — (lockdown del kernel, IOMMU) | — |
| Hipervisor | Hyper-V (tipo 1) | KVM | **W0** |

## Controladores, shell y WSL

| Concepto | Windows 11 | Linux | Hito |
|---|---|---|---|
| Drivers | `.sys` firmados por Microsoft (WHQL), `pnputil`, DISM `/Add-Driver` | módulos del kernel, DKMS, `modprobe` | W3 |
| Shell | PowerShell 7 (objetos .NET), `cmd` | bash/zsh (texto) | todos |
| Linux dentro / Windows dentro | WSL2 (VM ligera con kernel Linux real) | Wine, VM con KVM | W2/W8 |
| Red aislada para VMs | Conmutador Hyper-V *Private* | red libvirt `isolated` | W8 |
| Configurar una VM al primer arranque | cloud-init con ISO `CIDATA` (creada con IMAPI2) | cloud-init con `cloud-localds` | W8 |
| Ruta de búsqueda de módulos | `PSModulePath` (usuario en `HKCU\Environment`, más las carpetas de PowerShell) | `PYTHONPATH`, `perl -I`, `~/.local/lib` | W9 |
| Capa local que sobrevive a actualizaciones | overlay en `%ProgramData%` escrito por un servicio | `/etc` frente a `/usr`, *drop-ins* `*.d/`, `/usr/local` | W9 |
| Personalizar una imagen de instalación | DISM sobre `install.wim` | `mkosi`, `debootstrap`, `archiso` | W3/W9 |
| Firma de lo que se distribuye | Authenticode con sello de tiempo (Artifact Signing) | firma GPG del repositorio (`Release.gpg`) | W10 |
| Actualizar una aplicación | actualizador propio con UAC, winget | `apt`/`dnf` como root | W10 |
| Origen comprobable de una compilación | atestaciones de GitHub, SBOM | compilaciones reproducibles, SBOM | W10 |
| Fijar dependencias por contenido | `requirements.txt` con `--hash`, acciones por SHA | hashes en el fichero `Packages` firmado de `apt` | W10b |
| Instalar software en el primer arranque | `FirstLogonCommands` en `autounattend.xml` | `cloud-init` (`runcmd`), preseed `late_command` | W10c |
| Desempaquetar un archivo sin salir de la carpeta | comprobar cada ruta del zip (zip slip) | `tar` quita `/` y `..` por defecto | W10c |
| Comprobar el hardware sin tocarlo | CIM/WMI, `Get-Tpm`, `Confirm-SecureBootUEFI`, `Get-SecureBootUEFI db` | `dmidecode`, `/sys/class/tpm`, `mokutil --sb-state`, `/proc/cpuinfo` | W10d |
| Pasos en orden al primer inicio | un `.cmd` con `start "" /wait` (los FirstLogonCommands no se esperan) | `&&`, o unidades systemd con `After=` | W10d |
| Cuánto tardó el arranque | evento 100 de Diagnostics-Performance | `systemd-analyze`, `systemd-analyze blame` | W11 |
| Apps que arrancan con la sesión | claves `Run`, carpeta Inicio, `StartupApproved` | `~/.config/autostart/*.desktop` con `Hidden=true` | W11 |
| Perfil de energía | `powercfg /setactive <GUID>` | `powerprofilesctl set performance`, `tuned-adm` | W11 |
| Medir fotogramas | PresentMon (ETW) | MangoHud, `perf` | W11 |
| Limpieza automática | Sensor de almacenamiento | `systemd-tmpfiles`, `fstrim.timer` | W11 |
| Retrasar versiones nuevas del sistema | Windows Update para empresas (`DeferFeatureUpdates`) | quedarse en LTS, `apt-mark hold` | W11 |
| Auditoría de seguridad básica | `Get-MpComputerStatus`, `Get-NetFirewallProfile`, `Win32_DeviceGuard` | `lynis audit system`, `ufw status` | W12 |
| Copia que nunca borra en destino | `robocopy /E` sin `/MIR` ni `/PURGE`; comprobar con `/L` | `rsync -a` sin `--delete`; comprobar con `rsync -n` | W12 |
| Actualizar apps de una en una | `Update-WinGetPackage -Id` | `apt install --only-upgrade paquete` | W12 |
| Retener una versión | lista de GuildaOS (`guilda apps hold`) | `apt-mark hold` | W12 |
| Tarea semanal del usuario | `Register-ScheduledTask` con `RunLevel Limited` | `systemd --user` timer, `crontab -e` | W12 |
| Notificación de escritorio | `Windows.UI.Notifications` desde PowerShell 5.1 | `notify-send` | W12 |
| DNS cifrado | `Add-DnsClientDohServerAddress` + `Set-DnsClientServerAddress` | `systemd-resolved` con `DNSOverTLS=yes` | W12 |
| Latencia y jitter | `Test-Connection` | `ping`, `mtr` | W12 |
