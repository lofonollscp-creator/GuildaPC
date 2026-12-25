# SPDX-License-Identifier: GPL-3.0-or-later
# GuildaOS security audit (W12, ADR-0023): a read-only look at the protections a business PC should have on,
# with advice for each. It never changes anything: turning a protection on is left to the user, in Windows
# Security or Settings, and turning one off is never even suggested (CLAUDE.md, spec 3.5).

#Requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Guilda.Performance.psm1')

$script:Text = @{
    es = @{
        bitlocker = 'BitLocker'; defender = 'Antivirus'; firewall = 'Firewall'; secureBoot = 'Arranque seguro'; tpm = 'TPM'
        vbs = 'Integridad de memoria (VBS)'; uac = 'Control de cuentas (UAC)'; smartscreen = 'SmartScreen'; admins = 'Administradores'
        dailyAdmin = 'Tu cuenta'; rdp = 'Escritorio remoto'; smb1 = 'SMB 1.0'; guest = 'Cuenta de invitado'; updates = 'Actualizaciones'
        needAdmin = 'Solo se ve desde PowerShell como administrador.'
        blOn = 'El disco del sistema está cifrado.'; blOff = 'El disco del sistema no está cifrado: si roban o pierden el PC, se pueden leer los datos. Actívalo en el Panel de control > Cifrado de unidad BitLocker (Pro o superior; en Home, "Cifrado del dispositivo" en Configuración).'
        avOk = 'Microsoft Defender activo, protección en tiempo real activada, firmas de hace {0} día(s).'
        avOld = 'Las firmas del antivirus tienen {0} días: abre Seguridad de Windows y busca actualizaciones.'
        avRtOff = 'La protección en tiempo real está desactivada: actívala en Seguridad de Windows > Protección antivirus y contra amenazas.'
        avOther = 'Lo protege otro antivirus: {0}. Defender queda en modo pasivo, como debe ser.'
        avNone = 'No se ha encontrado ningún antivirus activo: abre Seguridad de Windows.'
        tamperOff = ' La protección contra alteraciones está desactivada: actívala en Seguridad de Windows.'
        fwOk = 'Activado en todos los perfiles de red.'; fwOff = 'Desactivado en: {0}. Actívalo en Seguridad de Windows > Firewall y protección de red.'
        sbOn = 'Activado.'; sbOff = 'Desactivado: actívalo en la configuración UEFI del PC (Windows 11 lo pide).'
        tpmOk = 'TPM {0} listo.'; tpmOff = 'No hay TPM listo: Windows 11, BitLocker y Windows Hello lo usan. Revisa la configuración UEFI.'
        vbsOn = 'Activada: aísla el núcleo de Windows del malware. GuildaOS no la desactiva nunca.'
        vbsOff = 'Desactivada. Si el PC la admite, actívala en Seguridad de Windows > Seguridad del dispositivo > Aislamiento del núcleo.'
        uacOk = 'Activado.'; uacOff = 'Desactivado: cualquier programa puede hacer cambios de administrador sin preguntar. Actívalo (Panel de control > Cuentas de usuario).'
        uacSilent = 'Activado, pero los administradores no ven la pregunta: súbelo a "Notificarme siempre" o al nivel por defecto.'
        ssOk = 'Sin políticas que lo desactiven.'; ssOff = 'Una política lo desactiva: quítala salvo que la empresa use otro filtro.'
        adminList = '{0} cuenta(s) de administrador: {1}.'; adminMany = 'Son muchas: cada una es una puerta. Deja solo las necesarias.'
        dailyIsAdmin = 'Trabajas con una cuenta de administrador. En una empresa, lo más seguro es usar una cuenta estándar a diario y otra de administrador solo para instalar (Configuración > Cuentas > Otros usuarios).'
        dailyStandard = 'Usas una cuenta estándar a diario. Bien.'
        rdpOff = 'Desactivado.'; rdpOn = 'Activado: si no lo usas, desactívalo en Configuración > Sistema > Escritorio remoto.'
        rdpNoNla = ' Además, no pide autenticación de red (NLA): actívala en la misma página.'
        smb1Off = 'No instalado.'; smb1On = 'Instalado: es un protocolo antiguo e inseguro. Quítalo en "Activar o desactivar las características de Windows" salvo que un aparato antiguo lo necesite.'
        guestOff = 'Desactivada.'; guestOn = 'Activada: desactívala (Administración de equipos > Usuarios locales).'
        updDays = 'La última actualización se instaló hace {0} día(s).'; updOld = 'Hace mucho: abre Windows Update.'
        unknown = 'No se ha podido leer.'
    }
    en = @{
        bitlocker = 'BitLocker'; defender = 'Antivirus'; firewall = 'Firewall'; secureBoot = 'Secure Boot'; tpm = 'TPM'
        vbs = 'Memory Integrity (VBS)'; uac = 'User Account Control'; smartscreen = 'SmartScreen'; admins = 'Administrators'
        dailyAdmin = 'Your account'; rdp = 'Remote Desktop'; smb1 = 'SMB 1.0'; guest = 'Guest account'; updates = 'Updates'
        needAdmin = 'Only visible from an elevated PowerShell.'
        blOn = 'The system drive is encrypted.'; blOff = 'The system drive is not encrypted: if the PC is stolen or lost, its data can be read. Turn it on in Control Panel > BitLocker Drive Encryption (Pro or higher; on Home, "Device encryption" in Settings).'
        avOk = 'Microsoft Defender on, real-time protection on, signatures {0} day(s) old.'
        avOld = 'The antivirus signatures are {0} days old: open Windows Security and check for updates.'
        avRtOff = 'Real-time protection is off: turn it on in Windows Security > Virus & threat protection.'
        avOther = 'Another antivirus protects it: {0}. Defender is in passive mode, as it should be.'
        avNone = 'No active antivirus was found: open Windows Security.'
        tamperOff = ' Tamper Protection is off: turn it on in Windows Security.'
        fwOk = 'On for every network profile.'; fwOff = 'Off for: {0}. Turn it on in Windows Security > Firewall & network protection.'
        sbOn = 'On.'; sbOff = 'Off: turn it on in the PC''s UEFI settings (Windows 11 requires it).'
        tpmOk = 'TPM {0} ready.'; tpmOff = 'No TPM is ready: Windows 11, BitLocker and Windows Hello use it. Check the UEFI settings.'
        vbsOn = 'On: it isolates the Windows kernel from malware. GuildaOS never turns it off.'
        vbsOff = 'Off. If the PC supports it, turn it on in Windows Security > Device security > Core isolation.'
        uacOk = 'On.'; uacOff = 'Off: any program can make administrator changes without asking. Turn it on (Control Panel > User Accounts).'
        uacSilent = 'On, but administrators are not asked: raise it to "Always notify" or the default level.'
        ssOk = 'No policy turns it off.'; ssOff = 'A policy turns it off: remove it unless your company uses another filter.'
        adminList = '{0} administrator account(s): {1}.'; adminMany = 'That is many: each one is a way in. Keep only the ones you need.'
        dailyIsAdmin = 'You work with an administrator account. In a business, the safest is a standard account for daily work and an administrator account only to install things (Settings > Accounts > Other users).'
        dailyStandard = 'You use a standard account day to day. Good.'
        rdpOff = 'Off.'; rdpOn = 'On: if you do not use it, turn it off in Settings > System > Remote Desktop.'
        rdpNoNla = ' It also does not require Network Level Authentication: turn that on on the same page.'
        smb1Off = 'Not installed.'; smb1On = 'Installed: an old, insecure protocol. Remove it in "Turn Windows features on or off" unless an old device needs it.'
        guestOff = 'Off.'; guestOn = 'On: turn it off (Computer Management > Local Users).'
        updDays = 'The last update was installed {0} day(s) ago.'; updOld = 'That is long ago: open Windows Update.'
        unknown = 'Could not be read.'
    }
}

function Get-GuildaSecurityText {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][ValidateSet('es', 'en')][string]$Language, [Parameter(Mandatory)][string]$Key, [object[]]$Argument = @())
    $t = $script:Text[$Language][$Key]
    if ($null -eq $t) { throw "No text '$Key'." }
    if ($Argument.Count) { $t -f $Argument } else { $t }
}

function Get-GuildaSecurityInventory {
    <#
    .SYNOPSIS
        Reads the state of the PC's protections. Read-only; a probe that fails (often for lack of
        elevation) gives $null, which the report shows as "only visible as administrator".
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()
    if (-not $IsWindows) { throw 'The security audit reads Windows (CIM, Defender, firewall, registry).' }
    function Read-Probe([scriptblock]$Probe) { try { & $Probe } catch { $null } }
    function Read-Value([string]$Key, [string]$Name) { Read-Probe { (Get-ItemProperty -LiteralPath $Key -Name $Name -ErrorAction Stop).$Name } }

    $elevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    $mp = Read-Probe { Get-MpComputerStatus }
    $av = @(Read-Probe { Get-CimInstance -Namespace root/SecurityCenter2 -ClassName AntiVirusProduct } | Where-Object { $_ } | ForEach-Object { [string]$_.displayName })
    $bl = if ($elevated) { Read-Probe { [string](Get-BitLockerVolume -MountPoint $env:SystemDrive).ProtectionStatus } } else { $null }
    $tpm = if ($elevated) { Read-Probe { Get-Tpm } } else { $null }
    $tpmVersion = if ($elevated) { Read-Probe { ([string](Get-CimInstance -Namespace root/cimv2/Security/MicrosoftTpm -ClassName Win32_Tpm).SpecVersion).Split(',')[0].Trim() } } else { $null }
    $dg = Read-Probe { Get-CimInstance -Namespace root/Microsoft/Windows/DeviceGuard -ClassName Win32_DeviceGuard }
    $admins = @(Read-Probe { Get-LocalGroupMember -SID 'S-1-5-32-544' } | Where-Object { $_ } | ForEach-Object { [string]$_.Name })
    # An administrator's unelevated token still lists them in Administrators (Get-LocalGroupMember).
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    $userIsAdmin = if ($elevated) { $true } elseif ($admins.Count) { $admins -contains $me } else { $null }
    $guest = Read-Probe { (Get-LocalUser | Where-Object { $_.SID.Value -match '-501$' } | Select-Object -First 1).Enabled }
    $lastUpdate = Read-Probe { (Get-HotFix | Where-Object InstalledOn | Sort-Object InstalledOn -Descending | Select-Object -First 1).InstalledOn }
    $system = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
    $ts = 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server'
    @{
        Elevated            = $elevated
        DefenderEnabled     = if ($mp) { [bool]$mp.AntivirusEnabled } else { $null }
        DefenderRealTime    = if ($mp) { [bool]$mp.RealTimeProtectionEnabled } else { $null }
        DefenderMode        = if ($mp) { [string]$mp.AMRunningMode } else { $null }
        SignatureAgeDays    = if ($mp) { [int]$mp.AntivirusSignatureAge } else { $null }
        TamperProtected     = if ($mp) { [bool]$mp.IsTamperProtected } else { $null }
        AntivirusProducts   = $av
        BitLocker           = $bl
        Firewall            = @(Read-Probe { Get-NetFirewallProfile } | Where-Object { $_ } | ForEach-Object { @{ Name = [string]$_.Name; Enabled = [bool]$_.Enabled } })
        SecureBoot          = if ($elevated) { Read-Probe { [bool](Confirm-SecureBootUEFI) } } else { $null }
        TpmReady            = if ($tpm) { [bool]$tpm.TpmReady } else { $null }
        TpmVersion          = $tpmVersion
        VbsRunning          = if ($dg) { [int]$dg.VirtualizationBasedSecurityStatus -eq 2 } else { $null }
        HvciRunning         = if ($dg) { @($dg.SecurityServicesRunning) -contains 2 } else { $null }
        EnableLUA           = Read-Value $system 'EnableLUA'
        ConsentPromptAdmin  = Read-Value $system 'ConsentPromptBehaviorAdmin'
        SmartScreenPolicy   = Read-Value 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System' 'EnableSmartScreen'
        Admins              = $admins
        UserIsAdmin         = $userIsAdmin
        RdpDenied           = Read-Value $ts 'fDenyTSConnections'
        RdpNla              = Read-Value "$ts\WinStations\RDP-Tcp" 'UserAuthentication'
        Smb1Installed       = Read-Probe { Test-Path -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Services\mrxsmb10' }
        GuestEnabled        = $guest
        LastUpdateDays      = if ($lastUpdate) { [math]::Floor(((Get-Date) - [datetime]$lastUpdate).TotalDays) } else { $null }
    }
}

function Get-GuildaSecurityCheck {
    <#
    .SYNOPSIS
        Turns a security inventory into checks (Id, Title, Status Ok/Info/Warn, Detail, Command). Pure.
    .NOTES
        Warn means a protection a business PC should have is off. Nothing here offers to turn one off.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject[]])]
    param(
        [Parameter(Mandatory)][hashtable]$Inventory,
        [ValidateSet('es', 'en')][string]$Language = (Get-GuildaPerformanceLanguage)
    )
    $inv = $Inventory
    $lang = $Language
    function Get-Msg([string]$Key, [object[]]$Arg = @()) { Get-GuildaSecurityText -Language $lang -Key $Key -Argument $Arg }
    $out = [Collections.Generic.List[pscustomobject]]::new()
    function Add-Check([string]$Id, [string]$Status, [string]$Detail, [string]$Command = '') {
        $out.Add([pscustomobject]@{ Id = $Id; Title = (Get-Msg $Id); Status = $Status; Detail = $Detail; Command = $Command })
    }
    function Get-Value([string]$Name) { if ($inv.ContainsKey($Name)) { $inv[$Name] } else { $null } }

    # Antivirus: Defender, or another product with Defender passive.
    $others = @(Get-Value 'AntivirusProducts' | Where-Object { $_ -and $_ -notmatch 'Defender' })
    if ((Get-Value 'DefenderMode') -match 'Passive' -and $others.Count) {
        Add-Check 'defender' 'Ok' (Get-Msg 'avOther' @($others -join ', '))
    } elseif ($null -eq (Get-Value 'DefenderEnabled')) {
        if ($others.Count) { Add-Check 'defender' 'Ok' (Get-Msg 'avOther' @($others -join ', ')) } else { Add-Check 'defender' 'Info' (Get-Msg 'unknown') 'start windowsdefender:' }
    } elseif (-not (Get-Value 'DefenderEnabled')) {
        if ($others.Count) { Add-Check 'defender' 'Ok' (Get-Msg 'avOther' @($others -join ', ')) } else { Add-Check 'defender' 'Warn' (Get-Msg 'avNone') 'start windowsdefender:' }
    } else {
        $tamper = if ((Get-Value 'TamperProtected') -eq $false) { Get-Msg 'tamperOff' } else { '' }
        $age = Get-Value 'SignatureAgeDays'
        if (-not (Get-Value 'DefenderRealTime')) { Add-Check 'defender' 'Warn' "$(Get-Msg 'avRtOff')$tamper" 'start windowsdefender:' }
        elseif ($null -ne $age -and $age -gt 7) { Add-Check 'defender' 'Warn' "$(Get-Msg 'avOld' @($age))$tamper" 'start windowsdefender:' }
        elseif ($tamper) { Add-Check 'defender' 'Warn' "$(Get-Msg 'avOk' @($age))$tamper" 'start windowsdefender:' }
        else { Add-Check 'defender' 'Ok' (Get-Msg 'avOk' @($age)) }
    }

    $fw = @(Get-Value 'Firewall' | Where-Object { $_ })
    if (-not $fw.Count) { Add-Check 'firewall' 'Info' (Get-Msg 'unknown') }
    else {
        $off = @($fw | Where-Object { -not $_.Enabled } | ForEach-Object { $_.Name })
        if ($off.Count) { Add-Check 'firewall' 'Warn' (Get-Msg 'fwOff' @($off -join ', ')) 'control firewall.cpl' } else { Add-Check 'firewall' 'Ok' (Get-Msg 'fwOk') }
    }

    switch (Get-Value 'BitLocker') {
        'On' { Add-Check 'bitlocker' 'Ok' (Get-Msg 'blOn') }
        'Off' { Add-Check 'bitlocker' 'Warn' (Get-Msg 'blOff') 'control /name Microsoft.BitLockerDriveEncryption' }
        default { Add-Check 'bitlocker' 'Info' (Get-Msg 'needAdmin') }
    }
    switch (Get-Value 'SecureBoot') {
        $true { Add-Check 'secureBoot' 'Ok' (Get-Msg 'sbOn') }
        $false { Add-Check 'secureBoot' 'Warn' (Get-Msg 'sbOff') }
        default { Add-Check 'secureBoot' 'Info' (Get-Msg 'needAdmin') }
    }
    switch (Get-Value 'TpmReady') {
        $true { Add-Check 'tpm' 'Ok' (Get-Msg 'tpmOk' @($(if (Get-Value 'TpmVersion') { Get-Value 'TpmVersion' } else { '' }))) }
        $false { Add-Check 'tpm' 'Warn' (Get-Msg 'tpmOff') }
        default { Add-Check 'tpm' 'Info' (Get-Msg 'needAdmin') }
    }
    switch (Get-Value 'HvciRunning') {
        $true { Add-Check 'vbs' 'Ok' (Get-Msg 'vbsOn') }
        $false { Add-Check 'vbs' 'Info' (Get-Msg 'vbsOff') 'start windowsdefender:' }
        default { Add-Check 'vbs' 'Info' (Get-Msg 'unknown') }
    }

    $lua = Get-Value 'EnableLUA'
    if ($null -eq $lua) { Add-Check 'uac' 'Info' (Get-Msg 'unknown') }
    elseif ([int]$lua -eq 0) { Add-Check 'uac' 'Warn' (Get-Msg 'uacOff') 'UserAccountControlSettings.exe' }
    elseif ($null -ne (Get-Value 'ConsentPromptAdmin') -and [int](Get-Value 'ConsentPromptAdmin') -eq 0) { Add-Check 'uac' 'Warn' (Get-Msg 'uacSilent') 'UserAccountControlSettings.exe' }
    else { Add-Check 'uac' 'Ok' (Get-Msg 'uacOk') }

    if ($null -ne (Get-Value 'SmartScreenPolicy') -and [int](Get-Value 'SmartScreenPolicy') -eq 0) { Add-Check 'smartscreen' 'Warn' (Get-Msg 'ssOff') }
    else { Add-Check 'smartscreen' 'Ok' (Get-Msg 'ssOk') }

    $admins = @(Get-Value 'Admins' | Where-Object { $_ })
    if ($admins.Count) {
        $d = Get-Msg 'adminList' @($admins.Count, ($admins -join ', '))
        if ($admins.Count -gt 3) { Add-Check 'admins' 'Warn' "$d $(Get-Msg 'adminMany')" 'lusrmgr.msc' } else { Add-Check 'admins' 'Ok' $d }
    } else { Add-Check 'admins' 'Info' (Get-Msg 'unknown') }
    if ($null -ne (Get-Value 'UserIsAdmin')) {
        if (Get-Value 'UserIsAdmin') { Add-Check 'dailyAdmin' 'Info' (Get-Msg 'dailyIsAdmin') 'start ms-settings:otherusers' } else { Add-Check 'dailyAdmin' 'Ok' (Get-Msg 'dailyStandard') }
    }

    $deny = Get-Value 'RdpDenied'
    if ($null -eq $deny -or [int]$deny -eq 1) { Add-Check 'rdp' 'Ok' (Get-Msg 'rdpOff') }
    else {
        $nla = Get-Value 'RdpNla'
        if ($null -ne $nla -and [int]$nla -eq 0) { Add-Check 'rdp' 'Warn' "$(Get-Msg 'rdpOn')$(Get-Msg 'rdpNoNla')" 'start ms-settings:remotedesktop' }
        else { Add-Check 'rdp' 'Info' (Get-Msg 'rdpOn') 'start ms-settings:remotedesktop' }
    }
    switch (Get-Value 'Smb1Installed') {
        $true { Add-Check 'smb1' 'Warn' (Get-Msg 'smb1On') 'optionalfeatures.exe' }
        $false { Add-Check 'smb1' 'Ok' (Get-Msg 'smb1Off') }
    }
    switch (Get-Value 'GuestEnabled') {
        $true { Add-Check 'guest' 'Warn' (Get-Msg 'guestOn') 'lusrmgr.msc' }
        $false { Add-Check 'guest' 'Ok' (Get-Msg 'guestOff') }
    }
    $days = Get-Value 'LastUpdateDays'
    if ($null -ne $days) {
        if ($days -gt 45) { Add-Check 'updates' 'Warn' "$(Get-Msg 'updDays' @($days)) $(Get-Msg 'updOld')" 'start ms-settings:windowsupdate' }
        else { Add-Check 'updates' 'Ok' (Get-Msg 'updDays' @($days)) }
    }
    $out.ToArray()
}

Export-ModuleMember -Function Get-GuildaSecurityText, Get-GuildaSecurityInventory, Get-GuildaSecurityCheck
