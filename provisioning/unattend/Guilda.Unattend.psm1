# SPDX-License-Identifier: GPL-3.0-or-later
# Generates autounattend.xml for an unattended Windows 11 install (milestone W1).
#
# Design rules (spec section 6, ADR-0008):
# - The local account is created with the documented LocalAccounts element; no OOBE bypass tricks.
# - Disks are NOT wiped unless explicitly requested (-DiskMode WipeDisk0 plus -ConfirmWipeDisk0):
#   by default Windows Setup asks where to install, which is the safe choice on physical PCs.
# - The password is stored with the unattend "PlainText=false" encoding, which is only Base64
#   (obfuscation, NOT encryption). The generated file must stay local and be deleted after use.

#Requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:Ns = 'urn:schemas-microsoft-com:unattend'
$script:WcmNs = 'http://schemas.microsoft.com/WMIConfig/2002/State'

# Keyboard/input locales and time zones used by the GuildaOS presets.
$script:LanguagePresets = @{
    'es-ES' = @{ InputLocale = '0c0a:0000040a'; TimeZone = 'Romance Standard Time' }
    'ca-ES' = @{ InputLocale = '0403:0000040a'; TimeZone = 'Romance Standard Time' }
    'en-US' = @{ InputLocale = '0409:00000409'; TimeZone = 'Pacific Standard Time' }
}

function ConvertTo-GuildaUnattendPassword {
    <# Encodes a password the way Windows Setup expects with PlainText=false: Base64(UTF-16LE(pw + 'Password')). #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][securestring]$Password, [ValidateSet('Password', 'AdministratorPassword')][string]$Suffix = 'Password')
    $plain = [Net.NetworkCredential]::new('', $Password).Password
    [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($plain + $Suffix))
}

function New-GuildaUnattendXml {
    <#
    .SYNOPSIS
        Builds the autounattend.xml document and returns it as a string.
    .PARAMETER UILanguage
        Setup and system UI language. It must exist in the ISO (use the es-ES ISO for es-ES).
    .PARAMETER ImageName
        Edition to install from a multi-edition ISO, e.g. 'Windows 11 Pro' (Spanish ISO: same name)
        or 'Windows 11 Enterprise Evaluation'. Leave empty to let Setup ask.
    .PARAMETER DiskMode
        Interactive (default): Setup asks for the target partition.
        WipeDisk0: erases disk 0 and creates EFI + MSR + Windows partitions. Requires -ConfirmWipeDisk0.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Pure function: builds and returns a string, changes nothing.')]
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [ValidateSet('es-ES', 'ca-ES', 'en-US')][string]$UILanguage = 'es-ES',
        [string]$InputLocale,
        [string]$TimeZone,
        [ValidatePattern('^$|^[A-Za-z0-9 ()-]{3,64}$')][string]$ImageName = '',
        [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._-]{0,19}$')][string]$UserName,
        [ValidateLength(1, 64)][string]$DisplayName,
        [Parameter(Mandatory)][securestring]$Password,
        [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9-]{0,14}$')][string]$ComputerName = 'GUILDAOS',
        [ValidateSet('Interactive', 'WipeDisk0')][string]$DiskMode = 'Interactive',
        [switch]$ConfirmWipeDisk0,
        [switch]$ForcePasswordChange,
        # Commands run once, elevated, at the first sign-in of the administrator (W3 builder).
        [string[]]$FirstLogonCommand = @()
    )

    if ($UserName -in 'Administrator', 'Administrador', 'Guest', 'Invitado', 'DefaultAccount', 'WDAGUtilityAccount') {
        throw "UserName '$UserName' is reserved by Windows."
    }
    if ($DiskMode -eq 'WipeDisk0' -and -not $ConfirmWipeDisk0) {
        throw 'DiskMode WipeDisk0 ERASES the whole first disk. Use it only for VMs, and pass -ConfirmWipeDisk0 to confirm.'
    }
    if ($Password.Length -lt 8) { throw 'Use a password of at least 8 characters.' }
    foreach ($c in $FirstLogonCommand) {
        if ([string]::IsNullOrWhiteSpace($c) -or $c.Length -gt 1024 -or $c -match '[\r\n\x00]') { throw 'Each FirstLogonCommand must be one non-empty line of at most 1024 characters.' }
    }

    $preset = $script:LanguagePresets[$UILanguage]
    if (-not $InputLocale) { $InputLocale = $preset.InputLocale }
    if (-not $TimeZone) { $TimeZone = $preset.TimeZone }
    if ($InputLocale -notmatch '^[0-9a-fA-F]{4}:[0-9a-fA-F]{8}(;[0-9a-fA-F]{4}:[0-9a-fA-F]{8})*$') { throw "Invalid InputLocale '$InputLocale'." }
    if ($TimeZone -notmatch '^[A-Za-z .()+-]{3,64}$') { throw "Invalid TimeZone '$TimeZone'." }
    if (-not $DisplayName) { $DisplayName = $UserName }

    $doc = [Xml.XmlDocument]::new()
    $null = $doc.AppendChild($doc.CreateXmlDeclaration('1.0', 'utf-8', $null))
    $root = $doc.CreateElement('unattend', $script:Ns)
    $null = $root.SetAttribute('xmlns:wcm', $script:WcmNs)
    $null = $doc.AppendChild($root)

    $el = {
        param([Xml.XmlNode]$Parent, [string]$Name, [string]$Text)
        $e = $doc.CreateElement($Name, $script:Ns)
        if ($PSBoundParameters.ContainsKey('Text')) { $e.InnerText = $Text }
        $null = $Parent.AppendChild($e)
        $e
    }
    $add = {
        param([Xml.XmlElement]$Element)
        $a = $doc.CreateAttribute('wcm', 'action', $script:WcmNs); $a.Value = 'add'
        $null = $Element.Attributes.Append($a)
    }
    $component = {
        param([Xml.XmlNode]$Settings, [string]$Name)
        $c = & $el $Settings 'component'
        $attrs = [ordered]@{ name = $Name; processorArchitecture = 'amd64'; publicKeyToken = '31bf3856ad364e35'; language = 'neutral'; versionScope = 'nonSxS' }
        foreach ($kv in $attrs.GetEnumerator()) {
            $null = $c.SetAttribute($kv.Key, $kv.Value)
        }
        $c
    }
    $international = {
        param([Xml.XmlNode]$Settings, [switch]$WinPE)
        $c = & $component $Settings ($(if ($WinPE) { 'Microsoft-Windows-International-Core-WinPE' } else { 'Microsoft-Windows-International-Core' }))
        if ($WinPE) { $s = & $el $c 'SetupUILanguage'; $null = & $el $s 'UILanguage' $UILanguage }
        $null = & $el $c 'InputLocale' $InputLocale
        $null = & $el $c 'SystemLocale' $UILanguage
        $null = & $el $c 'UILanguage' $UILanguage
        $null = & $el $c 'UserLocale' $UILanguage
    }

    # ---- windowsPE ------------------------------------------------------------------------------
    $pe = & $el $root 'settings'; $null = $pe.SetAttribute('pass', 'windowsPE')
    & $international $pe -WinPE
    $setup = & $component $pe 'Microsoft-Windows-Setup'
    if ($DiskMode -eq 'WipeDisk0') {
        $dc = & $el $setup 'DiskConfiguration'
        $disk = & $el $dc 'Disk'; & $add $disk
        $null = & $el $disk 'DiskID' '0'
        $null = & $el $disk 'WillWipeDisk' 'true'
        $cps = & $el $disk 'CreatePartitions'
        $layout = @(
            @{ Order = '1'; Type = 'EFI'; Size = '300' }
            @{ Order = '2'; Type = 'MSR'; Size = '16' }
            @{ Order = '3'; Type = 'Primary'; Extend = 'true' }
        )
        foreach ($p in $layout) {
            $cp = & $el $cps 'CreatePartition'; & $add $cp
            $null = & $el $cp 'Order' $p.Order
            $null = & $el $cp 'Type' $p.Type
            if ($p.ContainsKey('Size')) { $null = & $el $cp 'Size' $p.Size } else { $null = & $el $cp 'Extend' $p.Extend }
        }
        $mps = & $el $disk 'ModifyPartitions'
        $mods = @(
            @{ Order = '1'; PartitionID = '1'; Format = 'FAT32'; Label = 'System' }
            @{ Order = '2'; PartitionID = '2' }
            @{ Order = '3'; PartitionID = '3'; Format = 'NTFS'; Label = 'Windows'; Letter = 'C' }
        )
        foreach ($m in $mods) {
            $mp = & $el $mps 'ModifyPartition'; & $add $mp
            foreach ($k in 'Order', 'PartitionID', 'Format', 'Label', 'Letter') { if ($m.ContainsKey($k)) { $null = & $el $mp $k $m[$k] } }
        }
    }
    $ii = & $el $setup 'ImageInstall'
    $os = & $el $ii 'OSImage'
    if ($ImageName) {
        $from = & $el $os 'InstallFrom'
        $md = & $el $from 'MetaData'; & $add $md
        $null = & $el $md 'Key' '/IMAGE/NAME'
        $null = & $el $md 'Value' $ImageName
    }
    if ($DiskMode -eq 'WipeDisk0') {
        $to = & $el $os 'InstallTo'
        $null = & $el $to 'DiskID' '0'
        $null = & $el $to 'PartitionID' '3'
    }
    $ud = & $el $setup 'UserData'
    $null = & $el $ud 'AcceptEula' 'true'

    # ---- specialize -----------------------------------------------------------------------------
    $sp = & $el $root 'settings'; $null = $sp.SetAttribute('pass', 'specialize')
    $shellSp = & $component $sp 'Microsoft-Windows-Shell-Setup'
    $null = & $el $shellSp 'ComputerName' $ComputerName
    $null = & $el $shellSp 'TimeZone' $TimeZone

    # ---- oobeSystem -----------------------------------------------------------------------------
    $oobePass = & $el $root 'settings'; $null = $oobePass.SetAttribute('pass', 'oobeSystem')
    & $international $oobePass
    $shell = & $component $oobePass 'Microsoft-Windows-Shell-Setup'
    $oobe = & $el $shell 'OOBE'
    $null = & $el $oobe 'HideEULAPage' 'true'
    $null = & $el $oobe 'HideOEMRegistrationScreen' 'true'
    $null = & $el $oobe 'HideOnlineAccountScreens' 'true'
    $null = & $el $oobe 'ProtectYourPC' '3'
    $ua = & $el $shell 'UserAccounts'
    $las = & $el $ua 'LocalAccounts'
    $la = & $el $las 'LocalAccount'; & $add $la
    $pw = & $el $la 'Password'
    $null = & $el $pw 'Value' (ConvertTo-GuildaUnattendPassword -Password $Password)
    $null = & $el $pw 'PlainText' 'false'
    $null = & $el $la 'DisplayName' $DisplayName
    $null = & $el $la 'Group' 'Administrators'
    $null = & $el $la 'Name' $UserName
    $commands = [System.Collections.Generic.List[object]]::new()
    $i = 0
    foreach ($c in $FirstLogonCommand) { $i++; $commands.Add(@($c, "GuildaOS: first sign-in step $i")) }
    if ($ForcePasswordChange) { $commands.Add(@("net user `"$UserName`" /logonpasswordchg:yes", 'GuildaOS: require a new password at next sign-in')) }
    if ($commands.Count -gt 0) {
        $flc = & $el $shell 'FirstLogonCommands'
        $order = 0
        foreach ($c in $commands) {
            $order++
            $cmd = & $el $flc 'SynchronousCommand'; & $add $cmd
            $null = & $el $cmd 'Order' "$order"
            $null = & $el $cmd 'CommandLine' $c[0]
            $null = & $el $cmd 'Description' $c[1]
        }
    }
    $null = & $el $shell 'TimeZone' $TimeZone

    $sw = [IO.StringWriter]::new()
    $settings = [Xml.XmlWriterSettings]::new(); $settings.Indent = $true; $settings.Encoding = [Text.UTF8Encoding]::new($false)
    $w = [Xml.XmlWriter]::Create($sw, $settings)
    try { $doc.Save($w) } finally { $w.Dispose() }
    $sw.ToString()
}

Export-ModuleMember -Function New-GuildaUnattendXml, ConvertTo-GuildaUnattendPassword
