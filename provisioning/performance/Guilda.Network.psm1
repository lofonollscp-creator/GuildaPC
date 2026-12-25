# SPDX-License-Identifier: GPL-3.0-or-later
# GuildaOS network tools (W12, ADR-0023): latency, jitter and packet loss to the hosts you choose, and
# encrypted DNS (DNS over HTTPS) with Windows' own cmdlets, saved first so it can be put back.
#
# Encrypted DNS changes the PC's DNS servers, so it needs an elevated PowerShell, and it is refused on a PC
# joined to a company domain: there, DNS belongs to the company's servers.

#Requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Guilda.Performance.psm1')

# Public resolvers with DNS over HTTPS. Windows 11 already knows these templates; GuildaOS adds one only if
# it is missing. Sources: each provider's documentation (docs/verification/2026-12-w12.md).
$script:DnsProviders = [ordered]@{
    cloudflare = @{ Name = 'Cloudflare'; Template = 'https://cloudflare-dns.com/dns-query'; Servers = @('1.1.1.1', '1.0.0.1', '2606:4700:4700::1111', '2606:4700:4700::1001') }
    quad9      = @{ Name = 'Quad9'; Template = 'https://dns.quad9.net/dns-query'; Servers = @('9.9.9.9', '149.112.112.112', '2620:fe::fe', '2620:fe::9') }
    google     = @{ Name = 'Google'; Template = 'https://dns.google/dns-query'; Servers = @('8.8.8.8', '8.8.4.4', '2001:4860:4860::8888', '2001:4860:4860::8844') }
}
$script:TargetPattern = '^[A-Za-z0-9]([A-Za-z0-9.:-]{0,252}[A-Za-z0-9])?$'

function Get-GuildaDnsProvider { [CmdletBinding()][OutputType([System.Collections.Specialized.OrderedDictionary])] param() $script:DnsProviders }
function Get-GuildaDnsJournalPath { [CmdletBinding()][OutputType([string])] param() Join-Path (Get-GuildaPerformanceDataRoot) 'dns-journal.json' }

# =================================================================================================
# Latency
# =================================================================================================

function Invoke-GuildaPing {
    <# Backend: -Count pings; one latency in ms per reply, $null for each lost one. Mocked in tests. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Target, [int]$Count = 20)
    @(Test-Connection -TargetName $Target -Count $Count -TimeoutSeconds 2 -ErrorAction SilentlyContinue | ForEach-Object {
            if ([string]$_.Status -eq 'Success') { [double]$_.Latency } else { $null }
        })
}

function Get-GuildaLatencySummary {
    <#
    .SYNOPSIS
        Loss, minimum, average, maximum and jitter from a list of latencies ($null = lost). Pure.
    .NOTES
        Jitter is the mean absolute difference between consecutive replies, the way games and VoIP feel it.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Target, [Parameter(Mandatory)][AllowEmptyCollection()][AllowNull()][object[]]$Latency, [int]$Sent = 0)
    $sentCount = if ($Sent) { $Sent } else { $Latency.Count }
    $ok = @($Latency | Where-Object { $null -ne $_ } | ForEach-Object { [double]$_ })
    $jitter = if ($ok.Count -ge 2) { [math]::Round((@(for ($i = 1; $i -lt $ok.Count; $i++) { [math]::Abs($ok[$i] - $ok[$i - 1]) }) | Measure-Object -Average).Average, 1) } else { $null }
    [pscustomobject]@{
        Target  = $Target
        Sent    = $sentCount
        Lost    = $sentCount - $ok.Count
        LossPct = if ($sentCount) { [math]::Round(100 * ($sentCount - $ok.Count) / $sentCount, 1) } else { $null }
        MinMs   = if ($ok.Count) { ($ok | Measure-Object -Minimum).Minimum } else { $null }
        AvgMs   = if ($ok.Count) { [math]::Round(($ok | Measure-Object -Average).Average, 1) } else { $null }
        MaxMs   = if ($ok.Count) { ($ok | Measure-Object -Maximum).Maximum } else { $null }
        JitterMs = $jitter
        Status  = if (-not $ok.Count) { 'Warn' } elseif ((100 * ($sentCount - $ok.Count) / $sentCount) -gt 1 -or ($null -ne $jitter -and $jitter -gt 30)) { 'Warn' } elseif (($null -ne $jitter -and $jitter -gt 10) -or ($ok | Measure-Object -Average).Average -gt 100) { 'Info' } else { 'Ok' }
    }
}

function Get-GuildaDefaultGateway {
    <# The router's address, if any. #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    try { [string](Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction Stop | Sort-Object RouteMetric | Select-Object -First 1).NextHop } catch { $null }
}

function Get-GuildaConnectionType {
    <# 'WiFi', 'Ethernet' or $null for the adapter that carries the default route. #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    try {
        $route = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction Stop | Sort-Object RouteMetric | Select-Object -First 1
        $a = Get-NetAdapter -InterfaceIndex $route.InterfaceIndex -ErrorAction Stop
        if ([string]$a.PhysicalMediaType -match '802\.11') { 'WiFi' } elseif ([string]$a.PhysicalMediaType -match '802\.3') { 'Ethernet' } else { [string]$a.PhysicalMediaType }
    } catch { $null }
}

function Measure-GuildaNetwork {
    <#
    .SYNOPSIS
        Pings the router and public resolvers (or the hosts you give, such as a game server) and reports loss,
        latency and jitter, plus whether the PC is on Wi-Fi or cable.
    .EXAMPLE
        Measure-GuildaNetwork -Target eu.example-game.com -Count 30
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [ValidateScript({ $_ -match $script:TargetPattern })][string[]]$Target,
        [ValidateRange(4, 100)][int]$Count = 20
    )
    $targets = if ($Target) { $Target } else { @(@(Get-GuildaDefaultGateway) + @('1.1.1.1', '9.9.9.9') | Where-Object { $_ }) }
    $results = foreach ($t in $targets) { Get-GuildaLatencySummary -Target $t -Latency @(Invoke-GuildaPing -Target $t -Count $Count) -Sent $Count }
    [pscustomobject]@{ Connection = Get-GuildaConnectionType; Results = @($results) }
}

# =================================================================================================
# Encrypted DNS
# =================================================================================================

function Get-GuildaDnsState {
    <# Backend: per active adapter, its DNS servers and whether they were set by hand (static). #>
    [CmdletBinding()]
    param()
    foreach ($a in Get-NetAdapter -Physical | Where-Object Status -EQ 'Up') {
        $servers = @(Get-DnsClientServerAddress -InterfaceIndex $a.ifIndex | ForEach-Object { $_.ServerAddresses } | Where-Object { $_ })
        $reg = "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\$($a.InterfaceGuid)"
        $static = try { [bool]((Get-ItemProperty -LiteralPath $reg -Name NameServer -ErrorAction Stop).NameServer) } catch { $false }
        @{ InterfaceIndex = [int]$a.ifIndex; Name = [string]$a.Name; Servers = $servers; Static = $static }
    }
}

function Set-GuildaDnsServer {
    <# Backend: sets (or, with $null, resets to automatic) one adapter's DNS servers. Mocked in tests. #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][int]$InterfaceIndex, [string[]]$Servers)
    if (-not $PSCmdlet.ShouldProcess("interface $InterfaceIndex", 'Set DNS servers')) { return }
    if ($Servers) { Set-DnsClientServerAddress -InterfaceIndex $InterfaceIndex -ServerAddresses $Servers }
    else { Set-DnsClientServerAddress -InterfaceIndex $InterfaceIndex -ResetServerAddresses }
}

function Get-GuildaDohEntry {
    <# Backend: Windows' DoH entry for a server address, or $null. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Server)
    $e = Get-DnsClientDohServerAddress -ServerAddress $Server -ErrorAction SilentlyContinue
    if ($e) { @{ Server = $Server; Template = [string]$e.DohTemplate; AutoUpgrade = [bool]$e.AutoUpgrade; AllowFallbackToUdp = [bool]$e.AllowFallbackToUdp } } else { $null }
}

function Set-GuildaDohEntry {
    <# Backend: adds or updates a DoH entry (or removes it with -Remove). Mocked in tests. #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$Server, [string]$Template, [bool]$AutoUpgrade = $true, [bool]$AllowFallbackToUdp = $false, [switch]$Remove)
    if (-not $PSCmdlet.ShouldProcess($Server, 'Set the DNS over HTTPS entry')) { return }
    if ($Remove) { Remove-DnsClientDohServerAddress -ServerAddress $Server; return }
    if (Get-DnsClientDohServerAddress -ServerAddress $Server -ErrorAction SilentlyContinue) {
        Set-DnsClientDohServerAddress -ServerAddress $Server -DohTemplate $Template -AutoUpgrade $AutoUpgrade -AllowFallbackToUdp $AllowFallbackToUdp
    } else {
        Add-DnsClientDohServerAddress -ServerAddress $Server -DohTemplate $Template -AutoUpgrade $AutoUpgrade -AllowFallbackToUdp $AllowFallbackToUdp
    }
}

function Test-GuildaDomainJoined {
    <# True on a PC joined to an Active Directory domain. #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    try { [bool](Get-CimInstance -ClassName Win32_ComputerSystem).PartOfDomain } catch { $false }
}

function Set-GuildaEncryptedDns {
    <#
    .SYNOPSIS
        Uses an encrypted DNS provider on every active network adapter. What was there before is saved, and
        Reset-GuildaEncryptedDns puts it back.
    .DESCRIPTION
        For each of the provider's addresses, Windows' DNS over HTTPS entry is set to upgrade automatically
        and not to fall back to plain DNS. Then the adapters use those addresses.
    .EXAMPLE
        Set-GuildaEncryptedDns -Provider quad9
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'DNS is not a plural.')]
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][ValidateSet('cloudflare', 'quad9', 'google')][string]$Provider)
    if (Test-GuildaDomainJoined) { throw 'This PC belongs to a company domain: its DNS is managed by the company. GuildaOS does not change it.' }
    if (-not (Test-GuildaIsAdmin)) { throw 'Changing DNS needs an elevated PowerShell.' }
    $p = $script:DnsProviders[$Provider]
    $journal = Read-GuildaJsonFile -Path (Get-GuildaDnsJournalPath) -Default $null
    $adapters = @(Get-GuildaDnsState)
    if (-not $adapters.Count) { throw 'No active network adapter.' }
    if (-not $PSCmdlet.ShouldProcess(($adapters.Name -join ', '), "Use $($p.Name) encrypted DNS")) { return }
    # Keep the first saved state: switching providers twice must still restore the PC's original DNS.
    if (-not $journal) {
        $journal = @{
            At       = (Get-Date).ToUniversalTime().ToString('o')
            Adapters = $adapters
            Doh      = @($script:DnsProviders.Values | ForEach-Object { $_.Servers } | ForEach-Object { @{ Server = $_; Before = (Get-GuildaDohEntry -Server $_) } })
        }
        Write-GuildaJsonFile -Path (Get-GuildaDnsJournalPath) -Value $journal
    }
    $journal.Provider = $Provider
    Write-GuildaJsonFile -Path (Get-GuildaDnsJournalPath) -Value $journal
    foreach ($s in $p.Servers) { Set-GuildaDohEntry -Server $s -Template $p.Template -AutoUpgrade $true -AllowFallbackToUdp $false -Confirm:$false }
    foreach ($a in $adapters) { Set-GuildaDnsServer -InterfaceIndex $a.InterfaceIndex -Servers $p.Servers -Confirm:$false }
    [pscustomobject]@{ Provider = $p.Name; Adapters = @($adapters.Name); Servers = $p.Servers }
}

function Reset-GuildaEncryptedDns {
    <# Puts back the DNS servers and DoH entries saved by the first Set-GuildaEncryptedDns. #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'DNS is not a plural.')]
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param()
    if (-not (Test-GuildaIsAdmin)) { throw 'Changing DNS needs an elevated PowerShell.' }
    $journal = Read-GuildaJsonFile -Path (Get-GuildaDnsJournalPath) -Default $null
    if (-not $journal) { throw 'GuildaOS has not changed the DNS on this PC.' }
    if (-not $PSCmdlet.ShouldProcess('DNS', 'Restore the DNS settings saved before')) { return }
    $current = @{}; foreach ($a in @(Get-GuildaDnsState)) { $current[[int]$a.InterfaceIndex] = $a }
    foreach ($a in @($journal.Adapters)) {
        $index = [int]$a.InterfaceIndex
        if (-not $current.ContainsKey($index)) { continue }
        $servers = @($a.Servers | Where-Object { $_ -is [string] -and $_ -match '^[0-9A-Fa-f:.]{2,45}$' })
        if ($a.Static -and $servers.Count) { Set-GuildaDnsServer -InterfaceIndex $index -Servers $servers -Confirm:$false }
        else { Set-GuildaDnsServer -InterfaceIndex $index -Servers $null -Confirm:$false }
    }
    $known = @($script:DnsProviders.Values | ForEach-Object { $_.Servers })
    foreach ($d in @($journal.Doh)) {
        if ($d.Server -notin $known) { continue }
        $b = $d.Before
        if ($b) { Set-GuildaDohEntry -Server $d.Server -Template ([string]$b.Template) -AutoUpgrade ([bool]$b.AutoUpgrade) -AllowFallbackToUdp ([bool]$b.AllowFallbackToUdp) -Confirm:$false }
        elseif (Get-GuildaDohEntry -Server $d.Server) { Set-GuildaDohEntry -Server $d.Server -Remove -Confirm:$false }
    }
    Remove-Item -LiteralPath (Get-GuildaDnsJournalPath) -Force
    [pscustomobject]@{ Restored = $true }
}

function Get-GuildaEncryptedDnsStatus {
    <# The provider GuildaOS set, if any, and each adapter's DNS servers now. #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()
    $journal = Read-GuildaJsonFile -Path (Get-GuildaDnsJournalPath) -Default $null
    [pscustomobject]@{
        Provider = if ($journal -and $journal.ContainsKey('Provider')) { $journal.Provider } else { $null }
        Adapters = if ($IsWindows) { @(Get-GuildaDnsState) } else { @() }
    }
}

Export-ModuleMember -Function Get-GuildaDnsProvider, Get-GuildaDnsJournalPath, Invoke-GuildaPing, Get-GuildaLatencySummary, Get-GuildaDefaultGateway,
    Get-GuildaConnectionType, Measure-GuildaNetwork, Get-GuildaDnsState, Set-GuildaDnsServer, Get-GuildaDohEntry, Set-GuildaDohEntry,
    Test-GuildaDomainJoined, Set-GuildaEncryptedDns, Reset-GuildaEncryptedDns, Get-GuildaEncryptedDnsStatus
