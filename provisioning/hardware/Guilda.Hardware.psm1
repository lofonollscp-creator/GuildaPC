# SPDX-License-Identifier: GPL-3.0-or-later
# Read-only hardware check for GuildaOS: Windows 11 requirements, the GuildaOS floor (8 GB, 4 cores,
# 128 GB) and a profile recommendation. Nothing here changes the PC: it only reads CIM, the TPM and the
# Secure Boot variables. The firmware product key itself is never read, only its edition description.

#Requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The GuildaOS floor the owner chose (2026-12-11), and Windows 11's own minimum. Installed memory is
# compared at 90 %, because Windows reports a little less than the modules' size.
$script:Floor = @{ MemoryGB = 8; Cores = 4; DiskGB = 128 }
$script:Windows11 = @{ MemoryGB = 4; Cores = 2; DiskGB = 64 }
$script:FullMemoryGB = 16

$script:Text = @{
    es = @{
        arch = 'Arquitectura'; cpu = 'Procesador'; memory = 'Memoria'; disk = 'Disco'; firmware = 'Firmware UEFI'
        secureboot = 'Arranque seguro'; ca2023 = 'Certificado de arranque de 2023'; tpm = 'TPM 2.0'
        virt = 'Virtualización'; vbs = 'Seguridad basada en virtualización'; storage = 'Controlador de disco'
        network = 'Red'; licence = 'Licencia del firmware'; bitlocker = 'BitLocker'
        unknown = 'No se ha podido leer.'; elevate = 'Ejecútalo en un PowerShell como administrador para comprobarlo.'
        x64 = 'x64: la release de GuildaOS es para x64.'
        notx64 = 'GuildaOS solo tiene release para x64; este PC es {0}.'
        cores = '{0}: {1} núcleos, {2} procesadores lógicos.'
        coresLow = 'Menos de {0} núcleos: por debajo del mínimo de GuildaOS.'
        coresWin = 'Windows 11 necesita al menos 2 núcleos.'
        cpuList = 'Que el modelo esté en la lista de Windows 11 lo comprueba el programa de instalación (o la app Comprobación de estado del PC).'
        mem = '{0} GB instalados.'
        memWin = 'Windows 11 necesita 4 GB como mínimo.'
        memFloor = 'Por debajo de 8 GB, el mínimo de GuildaOS: usa el perfil "base".'
        memMid = 'Bien para "lite" y "standard". "full" funciona, pero irá lento.'
        memFull = 'Suficiente para todos los perfiles, también "full".'
        diskNone = 'No se ha encontrado ningún disco interno.'
        diskInfo = 'Disco interno mayor: {0} GB ({1}, {2}).'
        diskWin = 'Windows 11 necesita 64 GB como mínimo.'
        diskFloor = 'Por debajo de 128 GB, el mínimo de GuildaOS: con "full" se llenará.'
        hdd = 'Es un disco mecánico (HDD): todo irá lento. Mejor un SSD.'
        uefi = 'El PC arranca en modo UEFI.'
        legacy = 'El PC arranca en modo BIOS heredado. Windows 11 necesita UEFI: actívalo en la configuración del firmware antes de instalar (la instalación limpia crea las particiones GPT).'
        sbOn = 'Activado.'
        sbOff = 'Desactivado. Windows 11 lo pide y la ISO de GuildaOS lo usa: actívalo en la configuración UEFI (GuildaOS nunca lo desactiva).'
        caOk = 'La base de datos de arranque seguro ya confía en "Windows UEFI CA 2023".'
        caMissing = 'La base de datos de arranque seguro no tiene "Windows UEFI CA 2023": los medios de 2026 pueden no arrancar ("Secure Boot violation"). Antes de instalar, pasa Windows Update y las actualizaciones de firmware del fabricante. No desactives el arranque seguro.'
        tpmOk = 'Presente, versión {0}.'
        tpmOld = 'El TPM es {0}; Windows 11 pide 2.0.'
        tpmNone = 'No se ve ningún TPM. Activa el TPM del procesador (Intel PTT o AMD fTPM) en la configuración UEFI.'
        hv = 'En uso: Windows ya ejecuta su hipervisor (Hyper-V o VBS).'
        virtOn = 'Activada en el firmware.'
        virtOff = 'Desactivada en el firmware. Actívala (Intel VT-x o AMD-V) en la configuración UEFI: la necesitan WSL2, Hyper-V, Windows Sandbox y las VMs de prueba.'
        vbsOn = 'Activa, y debe seguir así. Con ella, VMware y VirtualBox no tienen virtualización anidada: Hyper-V y WSL2 dentro de una VM de VMware no arrancan. Para eso, usa la VM de Hyper-V con -NestedVirtualization.'
        vbsOff = 'No está activa.'
        vmd = '{0}: el programa de instalación puede no ver el disco. Pon el controlador Intel RST/VMD del fabricante del PC en builder\drivers (-DriverPath) al construir la ISO para este PC.'
        storageOk = 'No hay controladores Intel VMD/RST: el disco usa el controlador estándar.'
        netWired = 'Hay red por cable: {0}.'
        netWifi = 'Solo wifi ({0}). Los perfiles instalan programas con internet en el primer inicio de sesión. Si la ISO no trae el controlador de esta wifi, añade el del fabricante a builder\drivers o usa un adaptador Ethernet USB.'
        netNone = 'No se ha encontrado ningún adaptador de red físico.'
        licHome = 'La clave del firmware es de Windows 11 Home ({0}). La ISO de GuildaOS instala Pro, que no se activa con ella: construye la ISO con -ImageName ''Windows 11 Home'' (sin Hyper-V ni Windows Sandbox) o usa una licencia Pro. GuildaOS nunca se salta la activación.'
        licPro = 'La clave del firmware es de Windows 11 Pro ({0}).'
        licOther = 'Clave del firmware: {0}.'
        licNone = 'El firmware no trae clave de Windows. Tu licencia puede ser digital o comercial: comprueba la edición en Configuración > Sistema > Activación.'
        blOn = 'Activo en {0}. Antes de reinstalar, guarda la clave de recuperación fuera de este PC.'
        blOff = 'No está activo en {0}.'
        recNone = 'GuildaOS no recomienda instalarse en este PC: {0}'
    }
    en = @{
        arch = 'Architecture'; cpu = 'Processor'; memory = 'Memory'; disk = 'Disk'; firmware = 'UEFI firmware'
        secureboot = 'Secure Boot'; ca2023 = '2023 Secure Boot certificate'; tpm = 'TPM 2.0'
        virt = 'Virtualization'; vbs = 'Virtualization-based security'; storage = 'Disk controller'
        network = 'Network'; licence = 'Firmware licence'; bitlocker = 'BitLocker'
        unknown = 'Could not be read.'; elevate = 'Run it in an elevated PowerShell to check this.'
        x64 = 'x64: the GuildaOS release is for x64.'
        notx64 = 'GuildaOS only has an x64 release; this PC is {0}.'
        cores = '{0}: {1} cores, {2} logical processors.'
        coresLow = 'Fewer than {0} cores: below the GuildaOS minimum.'
        coresWin = 'Windows 11 needs at least 2 cores.'
        cpuList = 'Setup (or the PC Health Check app) checks that the model is on the Windows 11 list.'
        mem = '{0} GB installed.'
        memWin = 'Windows 11 needs at least 4 GB.'
        memFloor = 'Below 8 GB, the GuildaOS minimum: use the "base" profile.'
        memMid = 'Fine for "lite" and "standard". "full" works, but slowly.'
        memFull = 'Enough for every profile, "full" included.'
        diskNone = 'No internal disk was found.'
        diskInfo = 'Largest internal disk: {0} GB ({1}, {2}).'
        diskWin = 'Windows 11 needs at least 64 GB.'
        diskFloor = 'Below 128 GB, the GuildaOS minimum: "full" will fill it.'
        hdd = 'It is a hard disk (HDD): everything will be slow. An SSD is better.'
        uefi = 'The PC boots in UEFI mode.'
        legacy = 'The PC boots in legacy BIOS mode. Windows 11 needs UEFI: turn it on in the firmware settings before installing (a clean install creates GPT partitions).'
        sbOn = 'On.'
        sbOff = 'Off. Windows 11 asks for it and the GuildaOS ISO uses it: turn it on in the UEFI settings (GuildaOS never turns it off).'
        caOk = 'The Secure Boot database already trusts "Windows UEFI CA 2023".'
        caMissing = 'The Secure Boot database lacks "Windows UEFI CA 2023": 2026 media may not boot ("Secure Boot violation"). Before installing, run Windows Update and the maker''s firmware updates. Do not turn Secure Boot off.'
        tpmOk = 'Present, version {0}.'
        tpmOld = 'The TPM is {0}; Windows 11 needs 2.0.'
        tpmNone = 'No TPM is visible. Turn on the processor TPM (Intel PTT or AMD fTPM) in the UEFI settings.'
        hv = 'In use: Windows already runs its hypervisor (Hyper-V or VBS).'
        virtOn = 'On in the firmware.'
        virtOff = 'Off in the firmware. Turn it on (Intel VT-x or AMD-V) in the UEFI settings: WSL2, Hyper-V, Windows Sandbox and the test VMs need it.'
        vbsOn = 'On, and it should stay on. With it, VMware and VirtualBox have no nested virtualization: Hyper-V and WSL2 inside a VMware VM do not start. For those, use the Hyper-V VM with -NestedVirtualization.'
        vbsOff = 'Not running.'
        vmd = '{0}: Setup may not see the disk. Put the PC maker''s Intel RST/VMD driver in builder\drivers (-DriverPath) when you build the ISO for this PC.'
        storageOk = 'No Intel VMD/RST controller: the disk uses the standard driver.'
        netWired = 'Wired network present: {0}.'
        netWifi = 'Wi-Fi only ({0}). The profiles install software from the internet at the first sign-in. If the ISO lacks this Wi-Fi driver, add the maker''s driver to builder\drivers or use a USB Ethernet adapter.'
        netNone = 'No physical network adapter was found.'
        licHome = 'The firmware key is for Windows 11 Home ({0}). The GuildaOS ISO installs Pro, which does not activate with it: build the ISO with -ImageName ''Windows 11 Home'' (no Hyper-V or Windows Sandbox) or use a Pro licence. GuildaOS never bypasses activation.'
        licPro = 'The firmware key is for Windows 11 Pro ({0}).'
        licOther = 'Firmware key: {0}.'
        licNone = 'The firmware has no Windows key. Your licence may be digital or retail: check the edition in Settings > System > Activation.'
        blOn = 'On for {0}. Before reinstalling, save the recovery key outside this PC.'
        blOff = 'Not on for {0}.'
        recNone = 'GuildaOS does not recommend installing on this PC: {0}'
    }
}

$script:Options = @(
    @{ Key = '1'; Profile = 'base'; MinMemoryGB = 4
        es = 'base: GuildaOS y la capa de privacidad, sin programas.'
        en = 'base: GuildaOS and the privacy layer, no applications.' }
    @{ Key = '2'; Profile = 'lite'; MinMemoryGB = 8
        es = 'lite: base + lo esencial (PowerShell 7, PowerToys, Git, 7-Zip, KeePassXC, VLC, Claude Desktop).'
        en = 'lite: base + the essentials (PowerShell 7, PowerToys, Git, 7-Zip, KeePassXC, VLC, Claude Desktop).' }
    @{ Key = '3'; Profile = 'standard'; MinMemoryGB = 8
        es = 'standard: lite + navegadores y ofimática (Microsoft 365, GIMP, Inkscape).'
        en = 'standard: lite + browsers and office (Microsoft 365, GIMP, Inkscape).' }
    @{ Key = '4'; Profile = 'full'; MinMemoryGB = 16
        es = 'full: standard + desarrollo (VS Code, Claude Code, lenguajes, WSL2, Hyper-V). Mejor con 16 GB.'
        en = 'full: standard + development (VS Code, Claude Code, languages, WSL2, Hyper-V). Best with 16 GB.' }
    @{ Key = '5'; Profile = 'business'; MinMemoryGB = 8
        es = 'business: standard + Teams y mantenimiento; las versiones nuevas de Windows llegan 30 días después.'
        en = 'business: standard + Teams and maintenance; new Windows versions arrive 30 days later.' }
    @{ Key = '6'; Profile = 'gaming'; MinMemoryGB = 8
        es = 'gaming: lite + Steam (Epic, GOG y Discord opcionales); luego "guilda gaming" revisa la gráfica y los controladores.'
        en = 'gaming: lite + Steam (Epic, GOG and Discord optional); then "guilda gaming" checks the graphics and drivers.' }
    @{ Key = '0'; Profile = 'none'; MinMemoryGB = 0
        es = 'Ninguno por ahora (podrás elegirlo más tarde).'
        en = 'None for now (you can choose later).' }
)

function Get-GuildaUiLanguage {
    <# 'es' for Spanish or Catalan Windows, 'en' otherwise. #>
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Culture = (Get-UICulture).Name)
    if ($Culture -match '^(es|ca)(-|$)') { 'es' } else { 'en' }
}

function Get-GuildaHardwareText {
    <# One message of the check, in the given language, formatted with its arguments. #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][ValidateSet('es', 'en')][string]$Language,
        [Parameter(Mandatory)][string]$Key,
        [object[]]$Argument = @()
    )
    $t = $script:Text[$Language][$Key]
    if ($null -eq $t) { throw "No text '$Key'." }
    if ($Argument.Count) { $t -f $Argument } else { $t }
}

function Get-GuildaHardwareInventory {
    <#
    .SYNOPSIS
        Reads what the check needs from this Windows PC. Read-only; each probe that fails gives $null.
    .DESCRIPTION
        TPM, Secure Boot, the Secure Boot database and BitLocker need an elevated PowerShell; without it
        they stay $null and the check says so. The firmware product key is not read: only its edition
        description (OA3xOriginalProductKeyDescription).
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()
    if (-not $IsWindows) { throw 'The hardware inventory reads Windows (CIM, TPM, UEFI).' }
    function Read-Probe([scriptblock]$Probe) { try { & $Probe } catch { $null } }

    $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    $cpu = @(Read-Probe { Get-CimInstance -ClassName Win32_Processor })
    $cs = Read-Probe { Get-CimInstance -ClassName Win32_ComputerSystem }
    $mem = Read-Probe { (Get-CimInstance -ClassName Win32_PhysicalMemory | Measure-Object -Property Capacity -Sum).Sum / 1GB }
    if (-not $mem -and $cs) { $mem = $cs.TotalPhysicalMemory / 1GB }
    $firmware = if ($env:firmware_type) { $env:firmware_type } else { $null }

    $secureBoot = Read-Probe { [bool](Confirm-SecureBootUEFI) }
    if ($null -eq $secureBoot -and $firmware -eq 'Legacy') { $secureBoot = $false }
    $ca2023 = Read-Probe { [Text.Encoding]::ASCII.GetString((Get-SecureBootUEFI -Name db).Bytes) -match 'Windows UEFI CA 2023' }

    $tpm = Read-Probe { Get-CimInstance -Namespace 'root/cimv2/Security/MicrosoftTpm' -ClassName Win32_Tpm }
    $tpmPresent = if ($tpm) { $true } elseif ($admin) { $false } else { $null }
    $tpmVersion = if ($tpm) { (([string]$tpm.SpecVersion) -split ',')[0].Trim() } else { $null }

    $vbs = Read-Probe { (Get-CimInstance -Namespace 'root/Microsoft/Windows/DeviceGuard' -ClassName Win32_DeviceGuard).VirtualizationBasedSecurityStatus -eq 2 }
    $disks = @(Read-Probe { Get-PhysicalDisk } | Where-Object { $_ } | ForEach-Object {
            @{ Name = [string]$_.FriendlyName; SizeGB = [math]::Round($_.Size / 1GB); MediaType = [string]$_.MediaType; BusType = [string]$_.BusType }
        })
    $controllers = @(Read-Probe { Get-CimInstance -ClassName Win32_PnPEntity -Filter "PNPClass='SCSIAdapter' OR PNPClass='HDC'" } |
            Where-Object { $_ } | ForEach-Object { [string]$_.Name })
    $nics = @(Read-Probe { Get-NetAdapter -Physical } | Where-Object { $_ } | ForEach-Object {
            @{ Name = [string]$_.InterfaceDescription; Wireless = ([string]$_.PhysicalMediaType -match '802\.11') -or ($_.NdisPhysicalMedium -eq 9) }
        })
    $licence = Read-Probe { (Get-CimInstance -ClassName SoftwareLicensingService -Property OA3xOriginalProductKeyDescription).OA3xOriginalProductKeyDescription }
    $bitlocker = Read-Probe { [string](Get-BitLockerVolume -MountPoint $env:SystemDrive).ProtectionStatus -eq 'On' }

    @{
        IsAdmin                = $admin
        Architecture           = [string][Runtime.InteropServices.RuntimeInformation]::OSArchitecture
        CpuName                = if ($cpu) { ([string]$cpu[0].Name).Trim() } else { $null }
        Cores                  = if ($cpu) { [int]($cpu | Measure-Object -Property NumberOfCores -Sum).Sum } else { $null }
        LogicalProcessors      = if ($cpu) { [int]($cpu | Measure-Object -Property NumberOfLogicalProcessors -Sum).Sum } else { $null }
        VirtualizationFirmware = if ($cpu) { [bool]$cpu[0].VirtualizationFirmwareEnabled } else { $null }
        HypervisorPresent      = if ($cs) { [bool]$cs.HypervisorPresent } else { $null }
        MemoryGB               = if ($mem) { [math]::Round($mem, 1) } else { $null }
        Disks                  = $disks
        FirmwareType           = $firmware
        SecureBoot             = $secureBoot
        SecureBootCa2023       = $ca2023
        TpmPresent             = $tpmPresent
        TpmVersion             = $tpmVersion
        VbsRunning             = $vbs
        StorageControllers     = $controllers
        NetworkAdapters        = $nics
        Edition                = Read-Probe { (Get-CimInstance -ClassName Win32_OperatingSystem).Caption }
        FirmwareKeyEdition     = if ($licence) { [string]$licence } else { $null }
        BitLockerOn            = $bitlocker
        SystemDrive            = $env:SystemDrive
    }
}

function Get-GuildaInternalDisk {
    <# The largest disk that is not on USB, SD or a virtual bus, or $null. #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory)][hashtable]$Inventory)
    @($Inventory['Disks'] | Where-Object { $_ -and $_.BusType -notmatch '^(USB|SD|MMC|File Backed Virtual)$' } |
            Sort-Object { [double]$_.SizeGB } -Descending) | Select-Object -First 1
}

function Get-GuildaHardwareCheck {
    <#
    .SYNOPSIS
        Checks an inventory (Get-GuildaHardwareInventory) against Windows 11 and the GuildaOS floor.
    .OUTPUTS
        One object per item: Id, Title, Status (Ok, Info, Warn, Fail) and Detail. Fail means Windows 11
        or GuildaOS cannot be installed as is; Warn means it works with a cost, or needs a step first.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject[]])]
    param(
        [Parameter(Mandatory)][hashtable]$Inventory,
        [ValidateSet('es', 'en')][string]$Language = (Get-GuildaUiLanguage)
    )
    $inv = $Inventory
    $lang = $Language
    function Get-Msg([string]$Key, [object[]]$Arg = @()) { Get-GuildaHardwareText -Language $lang -Key $Key -Argument $Arg }
    $out = [Collections.Generic.List[pscustomobject]]::new()
    function Add-Check([string]$Id, [string]$Status, [string]$Detail) {
        $out.Add([pscustomobject]@{ Id = $Id; Title = (Get-Msg $Id); Status = $Status; Detail = $Detail })
    }
    $unknown = if ($inv['IsAdmin']) { Get-Msg 'unknown' } else { "$(Get-Msg 'unknown') $(Get-Msg 'elevate')" }

    $arch = [string]$inv['Architecture']
    if ($arch -eq 'X64') { Add-Check 'arch' 'Ok' (Get-Msg 'x64') } elseif ($arch) { Add-Check 'arch' 'Fail' (Get-Msg 'notx64' @($arch)) } else { Add-Check 'arch' 'Info' (Get-Msg 'unknown') }

    if ($null -ne $inv['Cores']) {
        $d = "$(Get-Msg 'cores' @($inv['CpuName'], $inv['Cores'], $inv['LogicalProcessors'])) $(Get-Msg 'cpuList')"
        if ($inv['Cores'] -lt $script:Windows11.Cores) { Add-Check 'cpu' 'Fail' "$d $(Get-Msg 'coresWin')" }
        elseif ($inv['Cores'] -lt $script:Floor.Cores) { Add-Check 'cpu' 'Warn' "$d $(Get-Msg 'coresLow' @($script:Floor.Cores))" }
        else { Add-Check 'cpu' 'Ok' $d }
    } else { Add-Check 'cpu' 'Info' (Get-Msg 'unknown') }

    $m = $inv['MemoryGB']
    if ($null -ne $m) {
        $d = Get-Msg 'mem' @($m)
        if ($m -lt 0.9 * $script:Windows11.MemoryGB) { Add-Check 'memory' 'Fail' "$d $(Get-Msg 'memWin')" }
        elseif ($m -lt 0.9 * $script:Floor.MemoryGB) { Add-Check 'memory' 'Warn' "$d $(Get-Msg 'memFloor')" }
        elseif ($m -lt 0.9 * $script:FullMemoryGB) { Add-Check 'memory' 'Ok' "$d $(Get-Msg 'memMid')" }
        else { Add-Check 'memory' 'Ok' "$d $(Get-Msg 'memFull')" }
    } else { Add-Check 'memory' 'Info' (Get-Msg 'unknown') }

    $disk = Get-GuildaInternalDisk -Inventory $inv
    if ($disk) {
        $d = Get-Msg 'diskInfo' @($disk.SizeGB, $disk.MediaType, $disk.BusType)
        if ($disk.MediaType -eq 'HDD') { $d = "$d $(Get-Msg 'hdd')" }
        if ($disk.SizeGB -lt $script:Windows11.DiskGB) { Add-Check 'disk' 'Fail' "$d $(Get-Msg 'diskWin')" }
        elseif ($disk.SizeGB -lt $script:Floor.DiskGB -or $disk.MediaType -eq 'HDD') {
            Add-Check 'disk' 'Warn' "$d$(if ($disk.SizeGB -lt $script:Floor.DiskGB) { " $(Get-Msg 'diskFloor')" })"
        } else { Add-Check 'disk' 'Ok' $d }
    } elseif ($inv.ContainsKey('Disks')) { Add-Check 'disk' 'Info' (Get-Msg 'diskNone') }

    switch ($inv['FirmwareType']) {
        'UEFI' { Add-Check 'firmware' 'Ok' (Get-Msg 'uefi') }
        'Legacy' { Add-Check 'firmware' 'Fail' (Get-Msg 'legacy') }
        default { Add-Check 'firmware' 'Info' (Get-Msg 'unknown') }
    }
    switch ($inv['SecureBoot']) {
        $true { Add-Check 'secureboot' 'Ok' (Get-Msg 'sbOn') }
        $false { Add-Check 'secureboot' 'Warn' (Get-Msg 'sbOff') }
        default { Add-Check 'secureboot' 'Info' $unknown }
    }
    switch ($inv['SecureBootCa2023']) {
        $true { Add-Check 'ca2023' 'Ok' (Get-Msg 'caOk') }
        $false { Add-Check 'ca2023' 'Warn' (Get-Msg 'caMissing') }
        default { Add-Check 'ca2023' 'Info' $unknown }
    }
    if ($inv['TpmPresent'] -eq $true) {
        $v = [string]$inv['TpmVersion']
        if ($v -like '2.*') { Add-Check 'tpm' 'Ok' (Get-Msg 'tpmOk' @($v)) } else { Add-Check 'tpm' 'Fail' (Get-Msg 'tpmOld' @($(if ($v) { $v } else { '?' }))) }
    } elseif ($inv['TpmPresent'] -eq $false) { Add-Check 'tpm' 'Fail' (Get-Msg 'tpmNone') }
    else { Add-Check 'tpm' 'Info' $unknown }

    if ($inv['HypervisorPresent'] -eq $true) { Add-Check 'virt' 'Ok' (Get-Msg 'hv') }
    elseif ($inv['VirtualizationFirmware'] -eq $true) { Add-Check 'virt' 'Ok' (Get-Msg 'virtOn') }
    elseif ($inv['VirtualizationFirmware'] -eq $false) { Add-Check 'virt' 'Warn' (Get-Msg 'virtOff') }
    else { Add-Check 'virt' 'Info' (Get-Msg 'unknown') }

    if ($inv['VbsRunning'] -eq $true) { Add-Check 'vbs' 'Info' (Get-Msg 'vbsOn') }
    elseif ($inv['VbsRunning'] -eq $false) { Add-Check 'vbs' 'Info' (Get-Msg 'vbsOff') }

    if ($inv.ContainsKey('StorageControllers')) {
        $vmd = @($inv['StorageControllers'] | Where-Object { $_ -match 'VMD|Rapid Storage|\bRST\b' })
        if ($vmd.Count) { Add-Check 'storage' 'Warn' (Get-Msg 'vmd' @($vmd -join ', ')) } else { Add-Check 'storage' 'Ok' (Get-Msg 'storageOk') }
    }

    if ($inv.ContainsKey('NetworkAdapters')) {
        $nics = @($inv['NetworkAdapters'] | Where-Object { $_ })
        $wired = @($nics | Where-Object { -not $_.Wireless })
        if ($wired.Count) { Add-Check 'network' 'Ok' (Get-Msg 'netWired' @(($wired.Name) -join ', ')) }
        elseif ($nics.Count) { Add-Check 'network' 'Info' (Get-Msg 'netWifi' @(($nics.Name) -join ', ')) }
        else { Add-Check 'network' 'Warn' (Get-Msg 'netNone') }
    }

    $key = [string]$inv['FirmwareKeyEdition']
    if ($key -match '\bCore') { Add-Check 'licence' 'Warn' (Get-Msg 'licHome' @($key)) }
    elseif ($key -match 'Professional') { Add-Check 'licence' 'Ok' (Get-Msg 'licPro' @($key)) }
    elseif ($key) { Add-Check 'licence' 'Info' (Get-Msg 'licOther' @($key)) }
    elseif ($inv.ContainsKey('FirmwareKeyEdition')) { Add-Check 'licence' 'Info' (Get-Msg 'licNone') }

    switch ($inv['BitLockerOn']) {
        $true { Add-Check 'bitlocker' 'Warn' (Get-Msg 'blOn' @($inv['SystemDrive'])) }
        $false { Add-Check 'bitlocker' 'Ok' (Get-Msg 'blOff' @($inv['SystemDrive'])) }
        default { if ($inv.ContainsKey('BitLockerOn')) { Add-Check 'bitlocker' 'Info' $unknown } }
    }
    $out.ToArray()
}

function Get-GuildaProfileOption {
    <# The profiles offered at the first sign-in, in menu order, with their text in one language. #>
    [CmdletBinding()]
    [OutputType([pscustomobject[]])]
    param([ValidateSet('es', 'en')][string]$Language = (Get-GuildaUiLanguage))
    foreach ($o in $script:Options) {
        [pscustomobject]@{ Key = $o.Key; Profile = $o.Profile; MinMemoryGB = $o.MinMemoryGB; Text = $o[$Language] }
    }
}

function Get-GuildaProfileRecommendation {
    <#
    .SYNOPSIS
        The profile to suggest for this PC, and the memory to give a test VM hosted on it.
    .DESCRIPTION
        full needs 16 GB, 4 cores, 128 GB and working virtualization (WSL2, Hyper-V); standard and lite
        need the GuildaOS floor (8 GB); below it, base. Unknown values do not lower the suggestion.
        A test VM gets half the host's memory, between 4 and 16 GB; below 8 GB the host is not suited.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][hashtable]$Inventory)
    $inv = $Inventory
    $m = $inv['MemoryGB']
    $disk = Get-GuildaInternalDisk -Inventory $inv
    $smallDisk = $disk -and $disk.SizeGB -lt $script:Floor.DiskGB
    $fewCores = $null -ne $inv['Cores'] -and $inv['Cores'] -lt $script:Floor.Cores
    $noVirt = $inv['HypervisorPresent'] -ne $true -and $inv['VirtualizationFirmware'] -eq $false
    $belowFloor = ($null -ne $m -and $m -lt 0.9 * $script:Floor.MemoryGB) -or $fewCores -or $smallDisk

    $profileName = if ($null -ne $m -and $m -lt 0.9 * $script:Floor.MemoryGB) { 'base' }
    elseif ($fewCores -or $smallDisk) { 'lite' }
    elseif (($null -eq $m -or $m -ge 0.9 * $script:FullMemoryGB) -and -not $noVirt) { 'full' }
    else { 'standard' }

    $vm = $null
    if ($null -ne $m -and $m -ge 0.9 * $script:Floor.MemoryGB) {
        # Windows reports a little less than the installed modules (15.3 for 16 GB): round up to an even size.
        $installed = 2 * [math]::Ceiling($m / 2)
        $vm = [int][math]::Min(16, [math]::Max(4, 2 * [math]::Floor($installed / 4)))
    }
    [pscustomobject]@{ Profile = $profileName; BelowFloor = [bool]$belowFloor; VmMemoryGB = $vm }
}

function Resolve-GuildaProfileChoice {
    <#
    The profile a menu answer selects: a key ('1'..'6', '0'), a profile name, or empty for the default.
    'none' when the person chose none; $null when the answer is not an option.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyString()][string]$Answer,
        [Parameter(Mandatory)][object[]]$Option,
        [Parameter(Mandatory)][string]$Default
    )
    $a = "$Answer".Trim().ToLowerInvariant()
    if (-not $a) { return $Default }
    foreach ($o in $Option) { if ($a -eq $o.Key -or $a -eq $o.Profile) { return $o.Profile } }
    $null
}

Export-ModuleMember -Function Get-GuildaUiLanguage, Get-GuildaHardwareText, Get-GuildaHardwareInventory, Get-GuildaInternalDisk,
    Get-GuildaHardwareCheck, Get-GuildaProfileOption, Get-GuildaProfileRecommendation, Resolve-GuildaProfileChoice
