# SPDX-License-Identifier: GPL-3.0-or-later
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.6.0' }

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
    Import-Module (Join-Path $RepoRoot 'learning/metrics/GuildaMetrics.psm1') -Force
}

Describe 'Get-GuildaMetricSnapshot' {
    BeforeEach {
        Mock -ModuleName GuildaMetrics Get-GuildaProbeOperatingSystem { [pscustomobject]@{ usedMemoryMB = 2100; build = '26200' } }
        Mock -ModuleName GuildaMetrics Get-GuildaProbeProcessCount { 140 }
        Mock -ModuleName GuildaMetrics Get-GuildaProbeServiceSummary { [pscustomobject]@{ total = 280; running = 110; automatic = 95 } }
        Mock -ModuleName GuildaMetrics Get-GuildaProbeScheduledTaskSummary { [pscustomobject]@{ total = 190; enabled = 150 } }
        Mock -ModuleName GuildaMetrics Get-GuildaProbeAppxSummary { [pscustomobject]@{ installedAllUsers = 90; provisioned = 30 } }
        Mock -ModuleName GuildaMetrics Get-GuildaProbeSystemDrive { [pscustomobject]@{ sizeGB = 80; usedGB = 24.5 } }
        Mock -ModuleName GuildaMetrics Get-GuildaProbeBoot { [pscustomobject]@{ bootTimeMs = 31000 } }
    }

    It 'collects every probe into a versioned snapshot' {
        $m = Get-GuildaMetricSnapshot -Label 'w0-clean'
        $m.schemaVersion | Should -Be 1
        $m.label | Should -Be 'w0-clean'
        $m.os.usedMemoryMB | Should -Be 2100
        $m.processes | Should -Be 140
        $m.services.running | Should -Be 110
        $m.boot.bootTimeMs | Should -Be 31000
        $m.notes | Should -HaveCount 0
    }

    It 'keeps going when a probe fails and records why' {
        Mock -ModuleName GuildaMetrics Get-GuildaProbeBoot { throw 'Access denied' }
        $m = Get-GuildaMetricSnapshot -Label 'not-elevated'
        $m.boot | Should -BeNullOrEmpty
        $m.processes | Should -Be 140
        $m.notes | Should -HaveCount 1
        $m.notes[0] | Should -BeLike 'boot unavailable: *Access denied*'
    }

    It 'rejects labels that are unsafe as file names' {
        { Get-GuildaMetricSnapshot -Label '../x' } | Should -Throw
        { Get-GuildaMetricSnapshot -Label 'Upper Case' } | Should -Throw
    }
}

Describe 'Compare-GuildaMetricSnapshot' {
    BeforeAll {
        $script:Before = [pscustomobject]@{
            schemaVersion = 1; os = @{ usedMemoryMB = 2000 }; processes = 150
            services = @{ total = 280; running = 110; automatic = 95 }; scheduledTasks = @{ total = 190; enabled = 150 }
            appx = @{ installedAllUsers = 90; provisioned = 30 }; systemDrive = @{ usedGB = 24 }; boot = @{ bootTimeMs = 30000 }
        }
        $script:After = [pscustomobject]@{
            schemaVersion = 1; os = @{ usedMemoryMB = 1500 }; processes = 120
            services = @{ total = 270; running = 95; automatic = 85 }; scheduledTasks = @{ total = 170; enabled = 120 }
            appx = @{ installedAllUsers = 60; provisioned = 12 }; systemDrive = @{ usedGB = 21 }; boot = $null
        }
    }

    It 'computes deltas and percentages' {
        $rows = Compare-GuildaMetricSnapshot -Before $Before -After $After
        $ram = $rows | Where-Object Metric -EQ 'RAM in use (MB)'
        $ram.Delta | Should -Be -500
        $ram.DeltaPercent | Should -Be -25
        ($rows | Where-Object Metric -EQ 'Processes').Delta | Should -Be -30
    }

    It 'leaves the delta empty when a metric is missing on one side' {
        $rows = Compare-GuildaMetricSnapshot -Before $Before -After $After
        ($rows | Where-Object Metric -EQ 'Boot time (ms)').Delta | Should -BeNullOrEmpty
    }

    It 'reads snapshots from JSON files' {
        $bp = Join-Path $TestDrive 'b.json'; $Before | ConvertTo-Json -Depth 5 | Set-Content $bp
        $ap = Join-Path $TestDrive 'a.json'; $After | ConvertTo-Json -Depth 5 | Set-Content $ap
        $rows = Compare-GuildaMetricSnapshot -Before $bp -After $ap
        ($rows | Where-Object Metric -EQ 'Appx provisioned').Delta | Should -Be -18
    }

    It 'rejects unknown schema versions' {
        $bad = [pscustomobject]@{ schemaVersion = 9 }
        { Compare-GuildaMetricSnapshot -Before $bad -After $After } | Should -Throw '*schemaVersion*'
    }
}
