# SPDX-License-Identifier: GPL-3.0-or-later
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.6.0' }

# W12 PC tools: security audit, backup, app updates and the weekly check, the report for several PCs, network
# tools and the local AI advisor. Windows backends (robocopy, winget, DNS cmdlets, ping) are mocked.

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
    $script:Perf = Join-Path $RepoRoot 'provisioning/performance'
    Import-Module (Join-Path $Perf 'Guilda.Performance.psm1') -Force
    foreach ($m in 'Guilda.Security', 'Guilda.Backup', 'Guilda.Apps', 'Guilda.Fleet', 'Guilda.Network', 'Guilda.LocalAI') { Import-Module (Join-Path $Perf "$m.psm1") -Force }

    function script:New-SecurityInventory {
        param([hashtable]$Change = @{})
        $i = @{
            Elevated = $true; DefenderEnabled = $true; DefenderRealTime = $true; DefenderMode = 'Normal'; SignatureAgeDays = 0; TamperProtected = $true
            AntivirusProducts = @('Windows Defender'); BitLocker = 'On'; Firewall = @(@{ Name = 'Domain'; Enabled = $true }, @{ Name = 'Private'; Enabled = $true }, @{ Name = 'Public'; Enabled = $true })
            SecureBoot = $true; TpmReady = $true; TpmVersion = '2.0'; VbsRunning = $true; HvciRunning = $true; EnableLUA = 1; ConsentPromptAdmin = 5; SmartScreenPolicy = $null
            Admins = @('PC\admin'); UserIsAdmin = $false; RdpDenied = 1; RdpNla = 1; Smb1Installed = $false; GuestEnabled = $false; LastUpdateDays = 5
        }
        foreach ($k in $Change.Keys) { $i[$k] = $Change[$k] }
        $i
    }
    function script:Get-Check([object[]]$Checks, [string]$Id) { $Checks | Where-Object Id -EQ $Id }
}

Describe 'Security audit' {
    It 'a well protected PC has no warnings' {
        $c = @(Get-GuildaSecurityCheck -Inventory (New-SecurityInventory) -Language en)
        @($c | Where-Object Status -EQ 'Warn') | Should -BeNullOrEmpty
        (Get-Check $c 'defender').Status | Should -Be 'Ok'
    }
    It 'warns on <case>' -ForEach @(
        @{ case = 'BitLocker off'; change = @{ BitLocker = 'Off' }; id = 'bitlocker' }
        @{ case = 'real-time protection off'; change = @{ DefenderRealTime = $false }; id = 'defender' }
        @{ case = 'old signatures'; change = @{ SignatureAgeDays = 12 }; id = 'defender' }
        @{ case = 'tamper protection off'; change = @{ TamperProtected = $false }; id = 'defender' }
        @{ case = 'a firewall profile off'; change = @{ Firewall = @(@{ Name = 'Public'; Enabled = $false }) }; id = 'firewall' }
        @{ case = 'UAC off'; change = @{ EnableLUA = 0 }; id = 'uac' }
        @{ case = 'UAC without prompts'; change = @{ ConsentPromptAdmin = 0 }; id = 'uac' }
        @{ case = 'SmartScreen off by policy'; change = @{ SmartScreenPolicy = 0 }; id = 'smartscreen' }
        @{ case = 'many administrators'; change = @{ Admins = @('a', 'b', 'c', 'd') }; id = 'admins' }
        @{ case = 'RDP without NLA'; change = @{ RdpDenied = 0; RdpNla = 0 }; id = 'rdp' }
        @{ case = 'SMB 1.0'; change = @{ Smb1Installed = $true }; id = 'smb1' }
        @{ case = 'guest on'; change = @{ GuestEnabled = $true }; id = 'guest' }
        @{ case = 'no update for 60 days'; change = @{ LastUpdateDays = 60 }; id = 'updates' }
        @{ case = 'Secure Boot off'; change = @{ SecureBoot = $false }; id = 'secureBoot' }
    ) {
        $c = @(Get-GuildaSecurityCheck -Inventory (New-SecurityInventory $change) -Language en)
        (Get-Check $c $id).Status | Should -Be 'Warn'
    }
    It 'another antivirus with Defender passive is fine' {
        $c = Get-GuildaSecurityCheck -Inventory (New-SecurityInventory @{ DefenderMode = 'Passive Mode'; DefenderEnabled = $false; AntivirusProducts = @('Windows Defender', 'ESET Security') }) -Language en
        (Get-Check $c 'defender').Status | Should -Be 'Ok'
        (Get-Check $c 'defender').Detail | Should -BeLike '*ESET Security*'
    }
    It 'says "only visible as administrator" instead of guessing' {
        $c = Get-GuildaSecurityCheck -Inventory (New-SecurityInventory @{ Elevated = $false; BitLocker = $null; SecureBoot = $null; TpmReady = $null }) -Language en
        foreach ($id in 'bitlocker', 'secureBoot', 'tpm') { (Get-Check $c $id).Status | Should -Be 'Info' }
        (Get-Check $c 'bitlocker').Detail | Should -BeLike '*elevated*'
    }
    It 'VBS off is information, never a suggestion to turn it off; on says GuildaOS never turns it off' {
        (Get-Check (Get-GuildaSecurityCheck -Inventory (New-SecurityInventory @{ HvciRunning = $false }) -Language en) 'vbs').Status | Should -Be 'Info'
        (Get-Check (Get-GuildaSecurityCheck -Inventory (New-SecurityInventory) -Language en) 'vbs').Detail | Should -BeLike '*never turns it off*'
    }
    It 'suggests a standard account for daily work, in Spanish too' {
        $c = Get-GuildaSecurityCheck -Inventory (New-SecurityInventory @{ UserIsAdmin = $true }) -Language es
        (Get-Check $c 'dailyAdmin').Detail | Should -BeLike '*cuenta estándar*'
        (Get-Check $c 'bitlocker').Title | Should -Be 'BitLocker'
    }
}

Describe 'Backup' {
    BeforeEach {
        $script:dataDir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        Mock -ModuleName Guilda.Backup Get-GuildaPerformanceDataRoot { $script:dataDir }
        $script:src = Join-Path $TestDrive "src-$([guid]::NewGuid().ToString('N'))"
        $script:dest = Join-Path $TestDrive "dest-$([guid]::NewGuid().ToString('N'))"
        $null = New-Item -ItemType Directory -Path $src, $dest -Force
        $script:calls = [Collections.Generic.List[object]]::new()
        $script:listCode = 0
        Mock -ModuleName Guilda.Backup Invoke-GuildaRobocopy { $script:calls.Add($Argument); if ($Argument -contains '/L') { $script:listCode } else { 1 } }
    }
    It 'never deletes at the destination, and a restore never overwrites' {
        $a = Get-GuildaRobocopyArgument -Source C:\a -Target D:\b
        $a | Should -Not -Contain '/MIR'
        $a | Should -Not -Contain '/PURGE'
        $a | Should -Contain '/E'
        $a | Should -Contain '/XJ'
        $r = Get-GuildaRobocopyArgument -Source D:\b -Target C:\a -NoOverwrite
        foreach ($x in '/XC', '/XN', '/XO') { $r | Should -Contain $x }
    }
    It 'refuses a destination inside a folder it backs up, or the other way round' {
        { Set-GuildaBackupConfig -Destination $src -Folders $src } | Should -Throw '*contain each other*'
        $inner = Join-Path $dest 'inner'; $null = New-Item -ItemType Directory -Path $inner
        { Set-GuildaBackupConfig -Destination $dest -Folders $inner } | Should -Throw '*contain each other*'
        { Set-GuildaBackupConfig -Destination (Join-Path $TestDrive 'nope') -Folders $src } | Should -Throw '*not reachable*'
    }
    It 'path containment: <child> in <parent> = <inside>' -ForEach @(
        @{ child = '/data/a/b'; parent = '/data/a'; inside = $true }
        @{ child = '/data/a'; parent = '/data/a/'; inside = $true }
        @{ child = '/data/ab'; parent = '/data/a'; inside = $false }
    ) { Test-GuildaPathInside -Child $child -Parent $parent | Should -Be $inside }
    It 'copies, verifies and records the last good backup: list exit <code> -> <status>' -ForEach @(
        @{ code = 0; status = 'Verified'; ok = $true }
        @{ code = 2; status = 'Verified'; ok = $true }
        @{ code = 1; status = 'Unverified'; ok = $true }
        @{ code = 8; status = 'Failed'; ok = $false }
    ) {
        $script:listCode = $code
        $null = Set-GuildaBackupConfig -Destination $dest -Folders $src
        $r = Invoke-GuildaBackup
        $r.Folders[0].Status | Should -Be $status
        $r.Ok | Should -Be $ok
        $r.Folders[0].Target | Should -BeLike "*GuildaBackup*$(Split-Path -Leaf $src)"
        $s = Get-GuildaBackupStatus
        if ($ok) { $s.AgeDays | Should -Be 0 } else { $s.AgeDays | Should -BeNullOrEmpty }
    }
    It 'reports a missing source folder instead of failing the rest' {
        $null = Set-GuildaBackupConfig -Destination $dest -Folders $src, (Join-Path $TestDrive 'gone')
        $r = Invoke-GuildaBackup
        ($r.Folders | Where-Object Status -EQ 'Missing') | Should -HaveCount 1
        $r.Ok | Should -BeTrue
    }
    It '-WhatIf copies nothing and records nothing' {
        $null = Set-GuildaBackupConfig -Destination $dest -Folders $src
        Invoke-GuildaBackup -WhatIf
        $script:calls | Should -HaveCount 0
        Test-Path (Join-Path $dataDir 'backup-state.json') | Should -BeFalse
    }
    It 'restores into a new folder by default, without overwriting' {
        $null = Set-GuildaBackupConfig -Destination $dest -Folders $src
        $name = Split-Path -Leaf $src
        $null = New-Item -ItemType Directory -Path (Get-GuildaBackupTarget -Destination $dest -Name $name) -Force
        $r = Restore-GuildaBackup -Folder $name
        $r.To | Should -BeLike "*GuildaRestore*$name"
        $script:calls[-1] | Should -Contain '/XO'
        { Restore-GuildaBackup -Folder 'NotBackedUp' } | Should -Throw '*no backup*'
    }
}

Describe 'Backup in the health report' {
    It 'backup: <case>' -ForEach @(
        @{ case = 'not set up'; b = @{ Configured = $false; AgeDays = $null }; status = 'Info' }
        @{ case = 'never succeeded'; b = @{ Configured = $true; AgeDays = $null }; status = 'Warn' }
        @{ case = '10 days old'; b = @{ Configured = $true; AgeDays = 10 }; status = 'Warn' }
        @{ case = 'recent'; b = @{ Configured = $true; AgeDays = 2 }; status = 'Ok' }
    ) {
        $c = Get-GuildaHealthCheck -Inventory @{ Backup = $b } -Language en
        ($c | Where-Object Id -EQ 'backup').Status | Should -Be $status
    }
}

Describe 'App updates' {
    BeforeEach {
        $script:dataDir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        Mock -ModuleName Guilda.Apps Get-GuildaPerformanceDataRoot { $script:dataDir }
        Mock -ModuleName Guilda.Apps Get-GuildaWinGetUpgradeable {
            @{ Id = 'Mozilla.Firefox'; Name = 'Firefox'; Installed = '140.0'; Available = '141.0' }
            @{ Id = 'VideoLAN.VLC'; Name = 'VLC'; Installed = '3.0.20'; Available = '3.0.21' }
        }
        Mock -ModuleName Guilda.Apps Invoke-GuildaWinGetUpdate { @{ Ok = $true; Message = 'Ok' } }
    }
    It 'holds an app, skips it with -All, and releases it again' {
        $null = Set-GuildaAppHold -Id Mozilla.Firefox -Held $true
        (Get-GuildaAppUpdate | Where-Object Id -EQ 'Mozilla.Firefox').Held | Should -BeTrue
        $r = Update-GuildaApp -All
        @($r).Id | Should -Be @('VideoLAN.VLC')
        $null = Set-GuildaAppHold -Id Mozilla.Firefox -Held $false
        Get-GuildaAppHold | Should -BeNullOrEmpty
    }
    It 'refuses an app with no update, and -WhatIf updates nothing' {
        { Update-GuildaApp -Id Nope.App } | Should -Throw '*no update*'
        Update-GuildaApp -All -WhatIf
        Should -Invoke -ModuleName Guilda.Apps Invoke-GuildaWinGetUpdate -Times 0
    }
    It 'the weekly summary lists warnings and app updates, and stays quiet otherwise' {
        $w = Get-GuildaWeeklyCheckSummary -Health @([pscustomobject]@{ Status = 'Warn'; Title = 'Disk C:' }) -Security @([pscustomobject]@{ Status = 'Ok'; Title = 'Firewall' }) -AppUpdates 3 -Language en
        $w.Notify | Should -BeTrue
        $w.Items | Should -HaveCount 2
        $w.Body | Should -BeLike '*Disk C:*3 app update*'
        (Get-GuildaWeeklyCheckSummary -Health @() -Security @() -AppUpdates 0 -Language en).Notify | Should -BeFalse
    }
    It 'escapes the notification text' {
        $x = ConvertTo-GuildaToastXml -Title 'A <b>&' -Body "x<script>`ny"
        $x | Should -Not -Match '<b>|<script>'
        $x | Should -Match '&lt;b&gt;&amp;'
        [xml]$x | Should -Not -BeNullOrEmpty
    }
    It 'the weekly task runs the check as the user, not elevated, and changes nothing' {
        $d = Get-GuildaWeeklyTaskDefinition -ScriptPath 'C:\Program Files\GuildaOS\provisioning\performance\Invoke-GuildaPerformance.ps1'
        $d.RunLevel | Should -Be 'Limited'
        $d.Arguments | Should -Match 'check -Notify$'
        $d.Arguments | Should -Not -Match 'update|ExecutionPolicy'
    }
}

Describe 'Report for several PCs' {
    It 'writes one JSON per PC with a safe file name' {
        $out = Join-Path $TestDrive 'reports'
        $r = New-GuildaPcReport -OutDirectory $out -Inventory @{ Computer = 'PC 01/..'; User = 'ana' } -Health @() -Security @() -Language en
        Split-Path -Leaf $r.Path | Should -Be 'PC_01_...json'
        (Get-Content $r.Path -Raw | ConvertFrom-Json).Format | Should -Be 'guildaos.pc-report/1'
    }
    It 'skips files that are not GuildaOS reports, and encodes everything in the page' {
        $dir = Join-Path $TestDrive 'fleet'
        $null = New-Item -ItemType Directory -Path $dir -Force
        $evil = @{ Format = 'guildaos.pc-report/1'; At = '2026-12-20T10:00:00Z'; Pc = @{ Computer = '<script>alert(1)</script>'; User = '"><img src=x onerror=alert(1)>' }
            Health = @(@{ Id = 'disk:C:'; Title = 'Disk'; Status = 'Warn" onclick="x'; Detail = '<b>low</b>' }); Security = @(@{ Id = 'bitlocker'; Title = 'BitLocker'; Status = 'Warn'; Detail = 'off' }) }
        $evil | ConvertTo-Json -Depth 6 | Set-Content (Join-Path $dir 'evil.json')
        '{"hello": 1}' | Set-Content (Join-Path $dir 'other.json')
        'not json' | Set-Content (Join-Path $dir 'bad.json')
        $read = Read-GuildaPcReport -Folder $dir
        $read.Reports | Should -HaveCount 1
        $read.Skipped | Should -HaveCount 2
        $html = ConvertTo-GuildaFleetHtml -Reports $read.Reports -Skipped $read.Skipped -Now ([datetime]'2026-12-25T10:00:00Z') -Language en
        $html | Should -Not -Match '<script|<img|onclick="x|<b>low'
        $html | Should -Match '&lt;script&gt;'
        $html | Should -Match "default-src 'none'"
        $html | Should -Match 'class="warn">1<'
        $html | Should -Match '5 d ago'
    }
}

Describe 'Network' {
    It 'summarises latency, jitter and loss' {
        $s = Get-GuildaLatencySummary -Target 1.1.1.1 -Latency @(10, 12, $null, 14, 10) -Sent 5
        $s.Lost | Should -Be 1
        $s.LossPct | Should -Be 20
        $s.AvgMs | Should -Be 11.5
        $s.JitterMs | Should -Be 2.7
        $s.Status | Should -Be 'Warn'
        (Get-GuildaLatencySummary -Target x -Latency @(10, 11, 10, 11) -Sent 4).Status | Should -Be 'Ok'
        (Get-GuildaLatencySummary -Target x -Latency @($null, $null) -Sent 2).Status | Should -Be 'Warn'
    }
    Context 'encrypted DNS' {
        BeforeEach {
            $script:dataDir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            Mock -ModuleName Guilda.Network Get-GuildaPerformanceDataRoot { $script:dataDir }
            Mock -ModuleName Guilda.Network Test-GuildaDomainJoined { $false }
            Mock -ModuleName Guilda.Network Test-GuildaIsAdmin { $true }
            $script:dns = @{ 7 = @{ InterfaceIndex = 7; Name = 'Ethernet'; Servers = @('192.168.1.1'); Static = $false }; 9 = @{ InterfaceIndex = 9; Name = 'Wi-Fi'; Servers = @('10.0.0.53'); Static = $true } }
            Mock -ModuleName Guilda.Network Get-GuildaDnsState { $script:dns.Values | ForEach-Object { $_.Clone() } }
            $script:set = @{}
            Mock -ModuleName Guilda.Network Set-GuildaDnsServer { $script:set[$InterfaceIndex] = $Servers; $script:dns[$InterfaceIndex].Servers = $Servers }
            $script:doh = @{ '1.1.1.1' = @{ Server = '1.1.1.1'; Template = 'https://cloudflare-dns.com/dns-query'; AutoUpgrade = $false; AllowFallbackToUdp = $true } }
            Mock -ModuleName Guilda.Network Get-GuildaDohEntry { $script:doh[$Server] }
            Mock -ModuleName Guilda.Network Set-GuildaDohEntry { if (Get-Variable -Name Remove -ValueOnly -ErrorAction Ignore) { $script:doh.Remove($Server) } else { $script:doh[$Server] = @{ Server = $Server; Template = $Template; AutoUpgrade = $AutoUpgrade; AllowFallbackToUdp = $AllowFallbackToUdp } } }
        }
        It 'refuses on a domain PC and without elevation' {
            Mock -ModuleName Guilda.Network Test-GuildaDomainJoined { $true }
            { Set-GuildaEncryptedDns -Provider quad9 } | Should -Throw '*company domain*'
            Mock -ModuleName Guilda.Network Test-GuildaDomainJoined { $false }
            Mock -ModuleName Guilda.Network Test-GuildaIsAdmin { $false }
            { Set-GuildaEncryptedDns -Provider quad9 } | Should -Throw '*elevated*'
        }
        It 'sets DoH with no plain-DNS fallback, keeps the first saved state, and reset puts everything back' {
            $null = Set-GuildaEncryptedDns -Provider cloudflare
            $script:set[7] | Should -Contain '1.1.1.1'
            $script:doh['1.1.1.1'].AllowFallbackToUdp | Should -BeFalse
            $script:doh['1.1.1.1'].AutoUpgrade | Should -BeTrue
            $null = Set-GuildaEncryptedDns -Provider quad9
            $script:set[9] | Should -Contain '9.9.9.9'
            $null = Reset-GuildaEncryptedDns
            $script:set[7] | Should -BeNullOrEmpty -Because 'DHCP DNS goes back to automatic'
            $script:set[9] | Should -Be @('10.0.0.53')
            $script:doh['1.1.1.1'].AllowFallbackToUdp | Should -BeTrue
            $script:doh.ContainsKey('9.9.9.9') | Should -BeFalse
            Test-Path (Join-Path $dataDir 'dns-journal.json') | Should -BeFalse
        }
        It 'reset ignores servers in a tampered journal that are not a known provider or not an address' {
            $null = New-Item -ItemType Directory -Path $dataDir -Force
            @{ Adapters = @(@{ InterfaceIndex = 9; Static = $true; Servers = @('evil;cmd', '10.9.9.9') }); Doh = @(@{ Server = '6.6.6.6'; Before = $null }) } |
                ConvertTo-Json -Depth 5 | Set-Content (Join-Path $dataDir 'dns-journal.json')
            $null = Reset-GuildaEncryptedDns
            $script:set[9] | Should -Be @('10.9.9.9')
            Should -Invoke -ModuleName Guilda.Network Set-GuildaDohEntry -Times 0
        }
    }
}

Describe 'Local AI advisor' {
    It '<case>' -ForEach @(
        @{ case = 'a 24 GB card fits the largest model'; vram = 24; ram = 32; suggested = 'gemma4:31b'; gpu = $true }
        @{ case = 'an 8 GB card suggests an 8B model'; vram = 8; ram = 16; suggested = 'llama3.1:8b'; gpu = $true }
        @{ case = 'integrated graphics use RAM'; vram = 0.5; ram = 16; suggested = 'llama3.1:8b'; gpu = $false }
        @{ case = '8 GB of RAM and no card gets a light model'; vram = 0; ram = 8; suggested = 'gemma4:e2b'; gpu = $false }
    ) {
        $a = Get-GuildaAiModelAdvice -VramGB $vram -RamGB $ram -Language en
        $a.OnGpu | Should -Be $gpu
        @($a.Models | Where-Object Model -EQ $suggested) | Should -HaveCount 1
        if ($case -like '*24 GB*' -or $case -like '*8 GB card*') { $a.Suggested | Should -Be $suggested }
        $a.Next[0] | Should -BeLike 'ollama pull *'
    }
    It 'too little memory suggests a cloud provider' {
        $a = Get-GuildaAiModelAdvice -VramGB 0 -RamGB 4 -Language es
        $a.Suggested | Should -BeNullOrEmpty
        $a.Summary | Should -BeLike '*nube*'
    }
}

Describe 'What the W12 tools never do' {
    It 'no module stops services or processes or touches security, boot, firewall or accounts' {
        $forbidden = '^(Stop-Service|Set-Service|Remove-Service|Stop-Process|Set-MpPreference|Add-MpPreference|Set-NetFirewallProfile|Set-NetFirewallRule|Disable-NetFirewallRule|New-NetFirewallRule|bcdedit(\.exe)?|sc(\.exe)?|taskkill(\.exe)?|manage-bde(\.exe)?|Suspend-BitLocker|Disable-BitLocker|Disable-TpmAutoProvisioning|Clear-Tpm|Set-LocalUser|New-LocalUser|Add-LocalGroupMember|Remove-LocalGroupMember|Enable-LocalUser|Disable-LocalUser|net(\.exe)?|netsh(\.exe)?|Set-ExecutionPolicy)$'
        foreach ($m in 'Guilda.Security', 'Guilda.Backup', 'Guilda.Apps', 'Guilda.Fleet', 'Guilda.Network', 'Guilda.LocalAI') {
            $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $Perf "$m.psm1"), [ref]$null, [ref]$null)
            $names = $ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() } | Where-Object { $_ }
            @($names | Where-Object { (Split-Path $_ -Leaf) -match $forbidden }) | Should -BeNullOrEmpty -Because $m
        }
    }
    It 'the security audit writes nothing at all' {
        $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $Perf 'Guilda.Security.psm1'), [ref]$null, [ref]$null)
        $names = $ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() } | Where-Object { $_ }
        $local = @('Add-Check', 'Set-StrictMode')
        @($names | Where-Object { $_ -notin $local -and $_ -match '^(Set|New|Remove|Add|Enable|Disable|Clear|Write|Install|Register|Start|Stop|Update|Restart)-' }) | Should -BeNullOrEmpty
    }
}

Describe 'Invoke-GuildaPerformance.ps1 W12 commands' {
    It 'knows every W12 command' {
        $set = @((Get-Command (Join-Path $Perf 'Invoke-GuildaPerformance.ps1')).Parameters['Command'].Attributes | Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] })[0].ValidValues
        foreach ($c in 'security', 'backup', 'apps', 'check', 'schedule', 'report', 'fleet', 'net', 'ai') { $set | Should -Contain $c }
    }
}
