# SPDX-License-Identifier: GPL-3.0-or-later
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.6.0' }

# W11 performance tools: health checks, startup apps with undo, game session, PresentMon summary and
# gaming advice. Windows backends (registry, powercfg, processes) are mocked; the data folder is TestDrive.

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
    Import-Module (Join-Path $RepoRoot 'provisioning/performance/Guilda.Performance.psm1') -Force

    function script:New-HealthInventory {
        param([hashtable]$Change = @{})
        $i = @{
            Boots = @(@{ At = '2026-12-13T08:00:00Z'; BootTimeMs = 25000 }); BootDegraders = @()
            MemoryTotalGB = 15.3; MemoryFreeGB = 4.0; CommitTotalGB = 20; CommitFreeGB = 8; UptimeDays = 2
            Volumes = @(@{ Drive = 'C:'; SizeGB = 476; FreeGB = 210 }); HasBattery = $true; OnAc = $true; PowerScheme = 'Balanced'
            StabilityIndex = 9.1; Crashes = @(); LastUpdateDays = 10; PendingReboot = $false
            StartupItems = @(@{ Name = 'OneDrive'; Location = 'UserRun'; Enabled = $true }); TopProcesses = @(@{ Name = 'msedge'; MemoryMB = 900 })
        }
        foreach ($k in $Change.Keys) { $i[$k] = $Change[$k] }
        $i
    }
    function script:Get-HealthStatus([hashtable]$Inventory, [string]$Id) {
        (Get-GuildaHealthCheck -Inventory $Inventory -Language en | Where-Object Id -EQ $Id).Status
    }
}

Describe 'Get-GuildaHealthCheck' {
    It 'a healthy laptop is all Ok, with power advice as Info' {
        $c = @(Get-GuildaHealthCheck -Inventory (New-HealthInventory) -Language en)
        @($c | Where-Object Status -EQ 'Warn') | Should -HaveCount 0
        ($c | Where-Object Id -EQ 'boot').Detail | Should -BeLike '*25 s*'
        ($c | Where-Object Id -EQ 'power').Detail | Should -BeLike '*ms-settings:powersleep*'
        ($c | Where-Object Id -EQ 'disk:C:').Title | Should -Be 'Disk C:'
    }
    It 'flags <id> as <status>' -ForEach @(
        @{ id = 'boot'; status = 'Warn'; change = @{ Boots = @(@{ BootTimeMs = 75000 }) } }
        @{ id = 'boot'; status = 'Info'; change = @{ Boots = @(@{ BootTimeMs = 45000 }) } }
        @{ id = 'boot'; status = 'Info'; change = @{ Boots = @() } }
        @{ id = 'memory'; status = 'Warn'; change = @{ MemoryFreeGB = 1.0 } }
        @{ id = 'commit'; status = 'Warn'; change = @{ CommitFreeGB = 1 } }
        @{ id = 'disk:C:'; status = 'Warn'; change = @{ Volumes = @(@{ Drive = 'C:'; SizeGB = 100; FreeGB = 5 }) } }
        @{ id = 'disk:C:'; status = 'Info'; change = @{ Volumes = @(@{ Drive = 'C:'; SizeGB = 100; FreeGB = 15 }) } }
        @{ id = 'uptime'; status = 'Info'; change = @{ UptimeDays = 20 } }
        @{ id = 'reboot'; status = 'Warn'; change = @{ PendingReboot = $true } }
        @{ id = 'stability'; status = 'Warn'; change = @{ StabilityIndex = 3.2 } }
        @{ id = 'updates'; status = 'Warn'; change = @{ LastUpdateDays = 60 } }
        @{ id = 'crashes'; status = 'Info'; change = @{ Crashes = @(@{ Name = 'game.exe'; Count = 4 }) } }
    ) {
        Get-HealthStatus (New-HealthInventory -Change $change) $id | Should -Be $status
    }
    It 'counts only enabled startup apps: <count> -> <status>' -ForEach @(
        @{ count = 8; status = 'Ok' }, @{ count = 9; status = 'Info' }, @{ count = 16; status = 'Warn' }
    ) {
        $items = @(1..$count | ForEach-Object { @{ Name = "App$_"; Location = 'UserRun'; Enabled = $true } }) + @(@{ Name = 'Off'; Location = 'UserRun'; Enabled = $false })
        Get-HealthStatus (New-HealthInventory -Change @{ StartupItems = $items }) 'startup' | Should -Be $status
    }
    It 'sums what delayed the boot by name, largest first' {
        $inv = New-HealthInventory -Change @{ BootDegraders = @(@{ Name = 'Slow.exe'; DegradationMs = 3000 }, @{ Name = 'Slow.exe'; DegradationMs = 2000 }, @{ Name = 'Other'; DegradationMs = 1000 }) }
        (Get-GuildaHealthCheck -Inventory $inv -Language en | Where-Object Id -EQ 'bootDegrade').Detail | Should -BeLike '*Slow.exe (+5 s), Other (+1 s)*'
    }
    It 'speaks Spanish' {
        (Get-GuildaHealthCheck -Inventory (New-HealthInventory) -Language es | Where-Object Id -EQ 'boot').Title | Should -Be 'Arranque'
    }
}

Describe 'Startup apps' {
    BeforeEach {
        $script:dataDir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        Mock -ModuleName Guilda.Performance Get-GuildaPerformanceDataRoot { $script:dataDir }
        Mock -ModuleName Guilda.Performance Test-GuildaIsAdmin { $false }
        $script:approved = @{}
        Mock -ModuleName Guilda.Performance Get-GuildaStartupEntry {
            switch ($Location) {
                'UserRun' { @(@{ Name = 'Spotify'; Command = 'C:\Users\u\Spotify.exe /minimized' }, @{ Name = 'Teams'; Command = 'ms-teams.exe' }) }
                'MachineRun' { @(@{ Name = 'SecurityHealth'; Command = '%windir%\system32\SecurityHealthSystray.exe' }, @{ Name = 'Vendor'; Command = 'C:\Program Files\Vendor\tray.exe' }) }
                default { @() }
            }
        }
        Mock -ModuleName Guilda.Performance Get-GuildaStartupApproved { $v = $script:approved["$Location|$Name"]; if ($null -ne $v) { , [byte[]]$v } else { $null } }
        Mock -ModuleName Guilda.Performance Set-GuildaStartupApproved { $script:approved["$Location|$Name"] = $Bytes }
    }
    It 'lists entries, on by default, and marks Windows Security as protected' {
        $items = @(Get-GuildaStartupItem)
        $items | Should -HaveCount 4
        ($items | Where-Object Name -EQ 'Spotify').Enabled | Should -BeTrue
        ($items | Where-Object Name -EQ 'SecurityHealth').Protected | Should -BeTrue
        ($items | Where-Object Name -EQ 'Vendor').Scope | Should -Be 'Machine'
    }
    It 'reads the StartupApproved first byte: <byte> -> <on>' -ForEach @(
        @{ byte = 2; on = $true }, @{ byte = 3; on = $false }, @{ byte = 6; on = $true }, @{ byte = 7; on = $false }
    ) {
        Test-GuildaStartupEnabled -Approved ([byte[]]@($byte, 0, 0, 0)) | Should -Be $on
    }
    It 'writes the 12-byte Task Manager format' {
        $b = ConvertTo-GuildaStartupApproved -Enabled $false -At ([datetime]::new(2026, 12, 13, 0, 0, 0, [DateTimeKind]::Utc))
        $b.Length | Should -Be 12
        $b[0] | Should -Be 3
        [BitConverter]::ToInt64($b, 4) | Should -Be ([datetime]::new(2026, 12, 13, 0, 0, 0, [DateTimeKind]::Utc)).ToFileTimeUtc()
    }
    It 'turns an app off, journals it, and undo puts it back' {
        $r = Set-GuildaStartupItem -Name Spotify -Enabled $false
        $r.Changed | Should -BeTrue
        (Get-GuildaStartupItem | Where-Object Name -EQ 'Spotify').Enabled | Should -BeFalse
        @(Get-GuildaStartupChange) | Should -HaveCount 1
        $u = Undo-GuildaStartupChange
        $u.Name | Should -Be 'Spotify'
        (Get-GuildaStartupItem | Where-Object Name -EQ 'Spotify').Enabled | Should -BeTrue
        $script:approved['UserRun|Spotify'] | Should -BeNullOrEmpty
        { Undo-GuildaStartupChange } | Should -Throw '*No startup change*'
    }
    It 'refuses to undo from a tampered journal: <case>' -ForEach @(
        @{ case = 'unknown location'; entry = @{ Location = 'Services'; Name = 'Spotify'; Before = $null } }
        @{ case = 'name not a startup entry'; entry = @{ Location = 'UserRun'; Name = 'Evil'; Before = $null } }
        @{ case = 'protected entry'; entry = @{ Location = 'MachineRun'; Name = 'SecurityHealth'; Before = $null } }
        @{ case = 'bad saved bytes'; entry = @{ Location = 'UserRun'; Name = 'Spotify'; Before = [Convert]::ToBase64String([byte[]](1..40)) } }
    ) {
        $null = New-Item -ItemType Directory -Path $script:dataDir -Force
        $record = @{ Id = 'ab12cd34'; At = '2026-12-13T00:00:00Z'; Enabled = $false; Undone = $false } + $entry
        ConvertTo-Json -InputObject @($record) | Set-Content -LiteralPath (Join-Path $script:dataDir 'startup-journal.json')
        { Undo-GuildaStartupChange } | Should -Throw
        Should -Invoke -ModuleName Guilda.Performance Set-GuildaStartupApproved -Times 0
    }
    It 'does nothing when the app is already in that state' {
        (Set-GuildaStartupItem -Name Teams -Enabled $true).Changed | Should -BeFalse
        Should -Invoke -ModuleName Guilda.Performance Set-GuildaStartupApproved -Times 0
    }
    It 'refuses Windows Security, unknown apps, and all-user apps without elevation' {
        { Set-GuildaStartupItem -Name SecurityHealth -Enabled $false } | Should -Throw '*Windows Security*'
        { Set-GuildaStartupItem -Name Nope -Enabled $false } | Should -Throw '*No startup app*'
        { Set-GuildaStartupItem -Name Vendor -Enabled $false } | Should -Throw '*elevated*'
    }
    It '-WhatIf changes nothing and writes no journal' {
        Set-GuildaStartupItem -Name Spotify -Enabled $false -WhatIf
        Should -Invoke -ModuleName Guilda.Performance Set-GuildaStartupApproved -Times 0
        Test-Path (Join-Path $script:dataDir 'startup-journal.json') | Should -BeFalse
    }
}

Describe 'Power schemes' {
    It 'parses powercfg lines in any language' {
        $l = ConvertFrom-GuildaPowerCfgLine -Line 'GUID del plan de energía: 381b4222-f694-41f0-9685-ff5bb260df2e  (Equilibrado) *'
        $l.Guid | Should -Be '381b4222-f694-41f0-9685-ff5bb260df2e'
        $l.Name | Should -Be 'Equilibrado'
        $l.Active | Should -BeTrue
        ConvertFrom-GuildaPowerCfgLine -Line 'Existing Power Schemes (* Active)' | Should -BeNullOrEmpty
    }
}

Describe 'Game session' {
    BeforeEach {
        $script:gmDir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        Mock -ModuleName Guilda.Performance Get-GuildaPerformanceDataRoot { $script:gmDir }
        $script:active = '381b4222-f694-41f0-9685-ff5bb260df2e'
        $script:schemes = @('381b4222-f694-41f0-9685-ff5bb260df2e', '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c')
        Mock -ModuleName Guilda.Performance Get-GuildaPowerScheme { $script:schemes | ForEach-Object { @{ Guid = $_; Name = 'x'; Active = $_ -eq $script:active } } }
        Mock -ModuleName Guilda.Performance Get-GuildaActivePowerScheme { @{ Guid = $script:active; Name = 'Balanced'; Active = $true } }
        Mock -ModuleName Guilda.Performance Invoke-GuildaPowerCfg { if ($Arguments[0] -eq '/setactive') { $script:active = $Arguments[1] } }
        Mock -ModuleName Guilda.Performance Get-GuildaOneDrivePath { 'C:\OneDrive\OneDrive.exe' }
        Mock -ModuleName Guilda.Performance Get-GuildaRunningProcess { if ($Name -eq 'OneDrive') { @([pscustomobject]@{ Id = 1 }) } else { @() } }
        Mock -ModuleName Guilda.Performance Start-GuildaExecutable { }
        Mock -ModuleName Guilda.Performance Close-GuildaProcessPolitely { $Name -eq 'Teams' }
    }
    It 'switches to High performance, pauses OneDrive, closes listed apps, and restores on stop' {
        $s = Start-GuildaGameMode -Config @{ CloseApps = @('Teams', 'Slack'); PowerPlan = $true; PauseOneDrive = $true }
        $s.Active | Should -BeTrue
        $s.Closed | Should -Be @('Teams')
        $script:active | Should -Be '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'
        Should -Invoke -ModuleName Guilda.Performance Start-GuildaExecutable -Times 1 -ParameterFilter { $ArgumentList -eq '/shutdown' }
        (Get-GuildaGameModeStatus).Active | Should -BeTrue
        $r = Stop-GuildaGameMode
        $r.Restored | Should -Be @('power', 'onedrive')
        $script:active | Should -Be '381b4222-f694-41f0-9685-ff5bb260df2e'
        Should -Invoke -ModuleName Guilda.Performance Start-GuildaExecutable -Times 1 -ParameterFilter { $ArgumentList -eq '/background' }
        (Get-GuildaGameModeStatus).Active | Should -BeFalse
    }
    It 'notes when the PC has no High performance plan, and starting twice changes nothing more' {
        $script:schemes = @('381b4222-f694-41f0-9685-ff5bb260df2e')
        $s = Start-GuildaGameMode -Config @{ CloseApps = @(); PowerPlan = $true; PauseOneDrive = $false }
        $s.Notes | Should -Contain 'no-high-performance-scheme'
        $null = Start-GuildaGameMode -Config @{ CloseApps = @(); PowerPlan = $true; PauseOneDrive = $false }
        Should -Invoke -ModuleName Guilda.Performance Invoke-GuildaPowerCfg -Times 0 -ParameterFilter { $Arguments[0] -eq '/setactive' }
        (Stop-GuildaGameMode).Restored | Should -HaveCount 0
    }
    It 'config drops system processes and odd names from CloseApps' {
        $path = Join-Path $TestDrive 'gamemode.json'
        '{ "CloseApps": ["Teams.exe", "explorer", "lsass", "bad;name", "Slack"], "PauseOneDrive": false }' | Set-Content $path
        $c = Get-GuildaGameModeConfig -Path $path
        $c.CloseApps | Should -Be @('Teams', 'Slack')
        $c.PauseOneDrive | Should -BeFalse
        $c.PowerPlan | Should -BeTrue
    }
}

Describe 'PresentMon summary' {
    It 'computes average, median and 1 % low FPS from FrameTime' {
        $csv = Join-Path $TestDrive 'pm.csv'
        $rows = @('Application,ProcessID,FrameTime') + @(1..99 | ForEach-Object { 'game.exe,1,10' }) + @('game.exe,1,50') + @('other.exe,2,100')
        $rows | Set-Content $csv
        $s = ConvertFrom-GuildaPresentMonCsv -Path $csv -ProcessName game.exe
        $s.Frames | Should -Be 100
        $s.Column | Should -Be 'FrameTime'
        $s.MedianFps | Should -Be 100
        $s.Low1Fps | Should -Be 100
        $s.Low01Fps | Should -Be 20
        $s.AvgFps | Should -Be ([math]::Round(1000 / 10.4, 1))
    }
    It 'falls back to MsBetweenPresents and skips NA rows' {
        $csv = Join-Path $TestDrive 'v1.csv'
        @('Application,MsBetweenPresents') + @(1..20 | ForEach-Object { 'g.exe,16.6' }) + @('g.exe,NA') | Set-Content $csv
        $s = ConvertFrom-GuildaPresentMonCsv -Path $csv
        $s.Column | Should -Be 'MsBetweenPresents'
        $s.Frames | Should -Be 20
    }
    It 'refuses too few frames and CSVs without a frame time column' {
        { Get-GuildaFrameTimeSummary -FrameTimeMs @(10, 10) } | Should -Throw '*Too few frames*'
        $csv = Join-Path $TestDrive 'bad.csv'
        @('Application,Foo', 'g.exe,1') | Set-Content $csv
        { ConvertFrom-GuildaPresentMonCsv -Path $csv } | Should -Throw '*frame time column*'
    }
    It 'compares runs and flags small changes as noise' {
        $c = Compare-GuildaBenchResult -Before @{ AvgFps = 60; Low1Fps = 40; MedianFps = 60 } -After @{ AvgFps = 66; Low1Fps = 44; MedianFps = 61 }
        $c.AvgFps | Should -Be 10
        $c.Noise | Should -BeFalse
        (Compare-GuildaBenchResult -Before @{ AvgFps = 60; Low1Fps = 40; MedianFps = 60 } -After @{ AvgFps = 61; Low1Fps = 40; MedianFps = 60 }).Noise | Should -BeTrue
    }
    It 'pins PresentMon by version, https URL, SHA-256 and signer' {
        $p = Get-GuildaPresentMonPin
        $p.Url | Should -BeLike "https://github.com/GameTechDev/PresentMon/releases/download/v$($p.Version)/*"
        $p.Url | Should -BeLike "*/$($p.FileName)"
        $p.Sha256 | Should -Match '^[0-9A-F]{64}$'
        $p.Signer | Should -Be 'Intel Corporation'
    }
}

Describe 'Get-GuildaGamingAdvice' {
    BeforeAll {
        # The owner's laptop: Core Ultra 5 125U with integrated graphics, soldered memory, VBS on.
        $script:laptop = @{
            Gpus = @(@{ Name = 'Intel(R) Graphics'; DriverVersion = '32.0.101.6000'; DriverDate = '2026-01-10' })
            MemoryModules = @(@{ CapacityGB = 8; FormFactor = 0; Locator = 'Controller0-ChannelA' }, @{ CapacityGB = 8; FormFactor = 0; Locator = 'Controller1-ChannelA' })
            HasBattery = $true; OnAc = $false; VbsRunning = $true
        }
    }
    It 'advises on the owner''s laptop: old driver, Intel app, soldered memory, battery, VBS explained' {
        $a = @(Get-GuildaGamingAdvice -Inventory $laptop -Language en -Today ([datetime]'2026-12-13'))
        ($a | Where-Object Id -EQ 'gpuDriver').Status | Should -Be 'Warn'
        ($a | Where-Object Id -EQ 'vendorApp').Command | Should -Be 'winget install --id Intel.IntelDriverAndSupportAssistant --exact'
        ($a | Where-Object Id -EQ 'memoryChannels').Detail | Should -BeLike '*soldered*16 GB*'
        ($a | Where-Object Id -EQ 'powerSource').Status | Should -Be 'Warn'
        ($a | Where-Object Id -EQ 'vbs').Detail | Should -BeLike '*never turns it off*'
        ($a | Where-Object Id -EQ 'gameMode').Command | Should -Be 'start ms-settings:gaming-gamemode'
        @($a | Where-Object Id -EQ 'hybrid') | Should -HaveCount 0
    }
    It 'warns about a single socketed module and points NVIDIA to its website, with hybrid graphics advice' {
        $inv = @{
            Gpus = @(@{ Name = 'NVIDIA GeForce RTX 4060 Laptop GPU'; DriverVersion = '32.0.15.6000'; DriverDate = '2026-11-20' }, @{ Name = 'Intel(R) UHD Graphics'; DriverVersion = '1'; DriverDate = '2026-11-01' })
            MemoryModules = @(@{ CapacityGB = 16; FormFactor = 12; Locator = 'DIMM 0' }); HasBattery = $false; OnAc = $true; VbsRunning = $false
        }
        $a = @(Get-GuildaGamingAdvice -Inventory $inv -Language en -Today ([datetime]'2026-12-13'))
        ($a | Where-Object Id -EQ 'memoryChannels').Status | Should -Be 'Warn'
        @($a | Where-Object Id -EQ 'vendorApp').Detail -join ' ' | Should -BeLike '*nvidia.com*'
        ($a | Where-Object Id -EQ 'hybrid').Command | Should -Be 'start ms-settings:display-advancedgraphics'
        @($a | Where-Object Id -EQ 'gpuDriver' | Where-Object Status -EQ 'Warn') | Should -HaveCount 0
    }
    It 'maps GPU names to vendors' {
        Get-GuildaGpuVendor -Name 'AMD Radeon RX 7600' | Should -Be 'AMD'
        Get-GuildaGpuVendor -Name 'Intel(R) Arc(TM) Graphics' | Should -Be 'Intel'
        Get-GuildaGpuVendor -Name 'Microsoft Basic Display Adapter' | Should -BeNullOrEmpty
    }
}

Describe 'Invoke-GuildaPerformance.ps1' {
    It 'parses and has help for every command' {
        $script = Join-Path $RepoRoot 'provisioning/performance/Invoke-GuildaPerformance.ps1'
        $errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($script, [ref]$null, [ref]$errors)
        $errors | Should -BeNullOrEmpty
        $ast.Extent.Text | Should -Match '\.SYNOPSIS\s+GuildaOS performance tools'
        @((Get-Command $script).Parameters['Command'].Attributes | Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] })[0].ValidValues | Should -Be @('health', 'startup', 'gamemode', 'bench', 'gaming')
    }
}

Describe 'What the performance tools never do' {
    It 'calls no command that stops services or processes, or touches security, boot or updates' {
        $forbidden = '^(Stop-Service|Set-Service|Remove-Service|New-Service|Stop-Process|Set-MpPreference|Add-MpPreference|Disable-WindowsOptionalFeature|Set-ProcessMitigation|bcdedit(\.exe)?|sc(\.exe)?|taskkill(\.exe)?|reagentc(\.exe)?|manage-bde(\.exe)?|Suspend-BitLocker|Disable-BitLocker|Set-NetFirewallProfile|netsh(\.exe)?)$'
        foreach ($file in Get-ChildItem (Join-Path $RepoRoot 'provisioning/performance') -Include '*.ps1', '*.psm1' -Recurse) {
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$null)
            $names = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() } | Where-Object { $_ }
            @($names | Where-Object { (Split-Path $_ -Leaf) -match $forbidden }) | Should -BeNullOrEmpty -Because $file.Name
        }
    }
    It 'writes no registry path outside StartupApproved' {
        $text = Get-Content -Raw (Join-Path $RepoRoot 'provisioning/performance/Guilda.Performance.psm1')
        $text | Should -Not -Match 'DeviceGuard\\\\Scenarios|HypervisorEnforcedCodeIntegrity|FeatureSettingsOverride|HwSchMode|GameDVR_|Windows Defender\\\\'
    }
}
