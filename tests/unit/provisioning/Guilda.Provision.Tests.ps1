# SPDX-License-Identifier: GPL-3.0-or-later
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.6.0' }

# The engine is exercised against an in-memory fake of the Windows backends (registry, Appx,
# optional features, language packs, hive loading), so its logic runs on any OS.

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
    $env:GUILDA_LOG_DIR = Join-Path ([IO.Path]::GetTempPath()) "guilda-test-logs-$([guid]::NewGuid())"
    Import-Module (Join-Path $RepoRoot 'provisioning/modules/Guilda.Provision/Guilda.Provision.psm1') -Force
    $script:ProfilesRoot = Join-Path $RepoRoot 'provisioning/profiles'
    $script:ProvisioningRoot = Join-Path $RepoRoot 'provisioning'

    function script:Initialize-FakeSystem {
        $script:Reg = @{}
        $script:Appx = @{ 'Microsoft.BingNews' = @{ Installed = $true; Provisioned = $true }; 'Microsoft.Copilot' = @{ Installed = $true; Provisioned = $false } }
        $script:Features = @{ 'Recall' = 'Enabled' }
        $script:Languages = @{ 'es-ES' = $true }
        $script:Mounts = 0; $script:Dismounts = 0

        Mock -ModuleName Guilda.Provision Get-GuildaRegistryValue {
            $k = "$Root|$Path|$Name"
            if ($script:Reg.ContainsKey($k)) { [pscustomobject]@{ Exists = $true; Kind = $script:Reg[$k].Kind; Value = $script:Reg[$k].Value } }
            else { [pscustomobject]@{ Exists = $false; Kind = $null; Value = $null } }
        }
        Mock -ModuleName Guilda.Provision Set-GuildaRegistryValue { $script:Reg["$Root|$Path|$Name"] = @{ Kind = $Kind; Value = $Value } }
        Mock -ModuleName Guilda.Provision Remove-GuildaRegistryValue { $script:Reg.Remove("$Root|$Path|$Name") }
        Mock -ModuleName Guilda.Provision Export-GuildaRegistryKey { $true }
        Mock -ModuleName Guilda.Provision Mount-GuildaDefaultUserHive { $script:Mounts++ }
        Mock -ModuleName Guilda.Provision Dismount-GuildaDefaultUserHive { $script:Dismounts++ }
        Mock -ModuleName Guilda.Provision Get-GuildaAppxState {
            if ($script:Appx.ContainsKey($Name)) { [pscustomobject]$script:Appx[$Name] } else { [pscustomobject]@{ Installed = $false; Provisioned = $false } }
        }
        Mock -ModuleName Guilda.Provision Remove-GuildaAppx { $script:Appx.Remove($Name) }
        Mock -ModuleName Guilda.Provision Get-GuildaOptionalFeatureState { if ($script:Features.ContainsKey($FeatureName)) { $script:Features[$FeatureName] } else { 'Absent' } }
        Mock -ModuleName Guilda.Provision Set-GuildaOptionalFeatureState { $script:Features[$FeatureName] = $State }
        Mock -ModuleName Guilda.Provision Test-GuildaLanguageInstalled { [bool]$script:Languages[$Language] }
        Mock -ModuleName Guilda.Provision Set-GuildaLanguagePack { $script:Languages[$Language] = ($State -eq 'Present') }
    }

    function script:Invoke-Base {
        param([string]$Mode = 'Apply', [string]$Edition = 'Pro', [string[]]$UserTargets = @('CurrentUser', 'DefaultUser'))
        $def = Get-GuildaProfile -Name base -ProfilesRoot $ProfilesRoot
        Invoke-GuildaProfile -Definition $def -Mode $Mode -Edition $Edition -UserTargets $UserTargets -StateRoot $script:StateRoot `
            -ProvisioningRoot $ProvisioningRoot -GuildaData $script:GuildaData
    }
}

AfterAll {
    if (Test-Path $env:GUILDA_LOG_DIR) { Remove-Item $env:GUILDA_LOG_DIR -Recurse -Force }
    Remove-Item Env:GUILDA_LOG_DIR -ErrorAction SilentlyContinue
}

Describe 'base profile definition' {
    It 'loads and validates' {
        $p = Get-GuildaProfile -Name base -ProfilesRoot $ProfilesRoot
        $p.Name | Should -Be 'base'
        @($p.Settings).Count | Should -BeGreaterThan 30
    }
    It 'documents every setting for the didactic mode (Explain in Spanish + Linux equivalent)' {
        $p = Get-GuildaProfile -Name base -ProfilesRoot $ProfilesRoot
        foreach ($s in $p.Settings) {
            $s.ContainsKey('Explain') | Should -BeTrue -Because $s.Id
            $s.ContainsKey('Linux') | Should -BeTrue -Because $s.Id
        }
    }
    It 'never touches the protections on the "never" list' {
        $p = Get-GuildaProfile -Name base -ProfilesRoot $ProfilesRoot
        $forbidden = 'Windows Defender', 'DisableAntiSpyware', 'EnableLUA', 'SmartScreen', 'EnableFirewall', 'BitLocker', 'FVE', 'DeviceGuard', 'HypervisorEnforcedCodeIntegrity', 'WindowsUpdate\DisableWindowsUpdateAccess', 'NoAutoUpdate'
        foreach ($s in $p.Settings | Where-Object Type -EQ 'Registry') {
            foreach ($f in $forbidden) { "$($s.Path)\$($s.Name)".Contains($f, [StringComparison]::OrdinalIgnoreCase) | Should -BeFalse -Because "$($s.Id) must not touch $f" }
        }
    }
    It 'ships the branding files it references' {
        $p = Get-GuildaProfile -Name base -ProfilesRoot $ProfilesRoot
        foreach ($s in $p.Settings | Where-Object Type -EQ 'File') { Join-Path $ProvisioningRoot $s.Source | Should -Exist }
    }
}

Describe 'profile validation' {
    BeforeEach { $script:Root = Join-Path $TestDrive ([guid]::NewGuid()); New-Item -ItemType Directory $Root | Out-Null }

    It 'rejects <case>' -ForEach @(
        @{ case = 'a bad Id'; s = "@{ Id = 'Bad Id'; Type = 'Registry'; Description = 'x' }"; err = '*Id*' }
        @{ case = 'an unknown type'; s = "@{ Id = 'a.b'; Type = 'Shell'; Description = 'x' }"; err = '*unsupported Type*' }
        @{ case = 'an absolute registry path'; s = "@{ Id = 'a.b'; Type = 'Registry'; Description = 'x'; Hive = 'Machine'; Path = 'HKLM:\SOFTWARE'; Name = 'n'; Kind = 'DWord'; Value = 1 }"; err = '*relative*' }
        @{ case = 'path traversal in a registry path'; s = "@{ Id = 'a.b'; Type = 'Registry'; Description = 'x'; Hive = 'Machine'; Path = 'SOFTWARE\..\SAM'; Name = 'n'; Kind = 'DWord'; Value = 1 }"; err = '*relative*' }
        @{ case = 'an unsupported value kind'; s = "@{ Id = 'a.b'; Type = 'Registry'; Description = 'x'; Hive = 'Machine'; Path = 'SOFTWARE\X'; Name = 'n'; Kind = 'Binary'; Value = 1 }"; err = '*Kind*' }
        @{ case = 'a file outside GuildaData'; s = "@{ Id = 'a.b'; Type = 'File'; Description = 'x'; Source = 'branding/x'; Destination = 'C:\Windows\System32\x.dll' }"; err = '*GuildaData*' }
        @{ case = 'a file source escaping the root'; s = "@{ Id = 'a.b'; Type = 'File'; Description = 'x'; Source = '../../etc/passwd'; Destination = '{GuildaData}\x' }"; err = '*relative*' }
        @{ case = 'an unknown edition'; s = "@{ Id = 'a.b'; Type = 'AppxPackage'; Description = 'x'; Name = 'A.B'; Editions = @('Ultimate') }"; err = '*edition*' }
        @{ case = 'a missing description'; s = "@{ Id = 'a.b'; Type = 'AppxPackage'; Name = 'A.B' }"; err = '*Description*' }
    ) {
        "@{ Settings = @( $s ) }" | Set-Content (Join-Path $Root 'p.psd1')
        { Get-GuildaProfile -Name p -ProfilesRoot $Root } | Should -Throw $err
    }

    It 'resolves includes and detects cycles' {
        "@{ Includes = @('b'); Settings = @() }" | Set-Content (Join-Path $Root 'a.psd1')
        "@{ Includes = @('a'); Settings = @() }" | Set-Content (Join-Path $Root 'b.psd1')
        { Get-GuildaProfile -Name a -ProfilesRoot $Root } | Should -Throw '*cycle*'
    }

    It 'detects duplicate Ids across includes' {
        $s = "@{ Id = 'dup.one'; Type = 'AppxPackage'; Description = 'x'; Name = 'A.B' }"
        "@{ Settings = @( $s ) }" | Set-Content (Join-Path $Root 'child.psd1')
        "@{ Includes = @('child'); Settings = @( $s ) }" | Set-Content (Join-Path $Root 'parent.psd1')
        { Get-GuildaProfile -Name parent -ProfilesRoot $Root } | Should -Throw '*Duplicate*'
    }

    It 'collects legal notices from includes' {
        "@{ LegalNotice = 'Child notice: only test what you own.'; Settings = @() }" | Set-Content (Join-Path $Root 'child.psd1')
        "@{ Includes = @('child'); LegalNotice = 'Parent notice: read this first.'; Settings = @() }" | Set-Content (Join-Path $Root 'parent.psd1')
        "@{ Settings = @() }" | Set-Content (Join-Path $Root 'plain.psd1')
        (Get-GuildaProfile -Name parent -ProfilesRoot $Root).LegalNotices | Should -Be @('Child notice: only test what you own.', 'Parent notice: read this first.')
        @((Get-GuildaProfile -Name plain -ProfilesRoot $Root).LegalNotices).Count | Should -Be 0
    }

    It 'rejects an empty or too short legal notice' {
        "@{ LegalNotice = '   short  '; Settings = @() }" | Set-Content (Join-Path $Root 'p.psd1')
        { Get-GuildaProfile -Name p -ProfilesRoot $Root } | Should -Throw '*LegalNotice*'
    }
}

Describe 'pentest profile definition' {
    It 'carries a bilingual legal notice and includes dev' {
        $p = Get-GuildaProfile -Name pentest -ProfilesRoot $ProfilesRoot
        @($p.LegalNotices).Count | Should -Be 1
        $p.LegalNotices[0] | Should -Match 'LEGAL NOTICE'
        $p.LegalNotices[0] | Should -Match 'AVISO LEGAL'
        @($p.Settings | Where-Object Id -Like 'dev.*').Count | Should -BeGreaterThan 0
    }
    It 'is not part of full, which therefore has no legal notice' {
        $full = Get-GuildaProfile -Name full -ProfilesRoot $ProfilesRoot
        @($full.LegalNotices).Count | Should -Be 0
        @($full.Settings | Where-Object Id -Like 'pentest.*').Count | Should -Be 0
    }
    It 'installs Kali in WSL and only winget packages on Windows, never a Defender change' {
        $p = Get-GuildaProfile -Name pentest -ProfilesRoot $ProfilesRoot
        $own = @($p.Settings | Where-Object Id -Like 'pentest.*')
        ($own | Where-Object Type -EQ 'WslDistribution').Distribution | Should -Be 'kali-linux'
        foreach ($s in $own) { $s.Type | Should -BeIn @('WslDistribution', 'WinGetPackage') -Because $s.Id }
    }
}

Describe 'Invoke-GuildaProfile' {
    BeforeEach {
        Initialize-FakeSystem
        $script:StateRoot = Join-Path $TestDrive "state-$([guid]::NewGuid())"
        $script:GuildaData = Join-Path $TestDrive "data-$([guid]::NewGuid())"
    }

    It 'Test mode reports changes without touching anything' {
        $r = Invoke-Base -Mode Test
        @($r | Where-Object Action -EQ 'WouldChange').Count | Should -BeGreaterThan 0
        @($r | Where-Object Action -EQ 'Changed').Count | Should -Be 0
        Should -Invoke -ModuleName Guilda.Provision Set-GuildaRegistryValue -Times 0
        Should -Invoke -ModuleName Guilda.Provision Remove-GuildaAppx -Times 0
        Join-Path $StateRoot 'runs' | Should -Not -Exist
    }

    It 'applies, journals and is idempotent (second run: no changes)' {
        $first = Invoke-Base
        @($first | Where-Object Action -EQ 'Failed') | Should -HaveCount 0
        @($first | Where-Object Action -EQ 'Changed').Count | Should -BeGreaterThan 0
        $script:Reg['HKLM|SOFTWARE\Policies\Microsoft\Windows\WindowsAI|AllowRecallEnablement'].Value | Should -Be 0
        $script:Features['Recall'] | Should -Be 'Disabled'
        $script:Appx.ContainsKey('Microsoft.Copilot') | Should -BeFalse
        $script:Languages['ca-ES'] | Should -BeTrue

        $journal = Get-GuildaProvisionRun -StateRoot $StateRoot | Select-Object -First 1
        @($journal.entries).Count | Should -Be @($first | Where-Object Action -EQ 'Changed').Count

        $second = Invoke-Base
        @($second | Where-Object { $_.Action -in 'Changed', 'WouldChange', 'Failed' }) | Should -HaveCount 0
    }

    It 'applies user settings to the current user AND the default user hive, mounting it once' {
        $null = Invoke-Base
        $script:Reg['HKCU|SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced|HideFileExt'].Value | Should -Be 0
        $script:Reg['HKDU|SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced|HideFileExt'].Value | Should -Be 0
        $script:Mounts | Should -Be 1
        $script:Dismounts | Should -Be 1
    }

    It 'skips the default hive when only the current user is targeted' {
        $null = Invoke-Base -UserTargets CurrentUser
        $script:Mounts | Should -Be 0
        $script:Reg.Keys | Where-Object { $_ -like 'HKDU|*' } | Should -BeNullOrEmpty
    }

    It 'adapts to the edition: <edition>' -ForEach @(
        @{ edition = 'Pro'; telemetry = 1; lockscreen = $false; copilotPolicy = $true }
        @{ edition = 'Enterprise'; telemetry = 0; lockscreen = $true; copilotPolicy = $true }
        @{ edition = 'Home'; telemetry = 1; lockscreen = $false; copilotPolicy = $false }
    ) {
        $r = Invoke-Base -Edition $edition
        $script:Reg['HKLM|SOFTWARE\Policies\Microsoft\Windows\DataCollection|AllowTelemetry'].Value | Should -Be $telemetry
        $script:Reg.ContainsKey('HKLM|SOFTWARE\Policies\Microsoft\Windows\Personalization|LockScreenImage') | Should -Be $lockscreen
        $script:Reg.ContainsKey('HKCU|SOFTWARE\Policies\Microsoft\Windows\WindowsAI|RemoveMicrosoftCopilotApp') | Should -Be $copilotPolicy
        if (-not $lockscreen) { ($r | Where-Object Id -EQ 'branding.lockscreen').Action | Should -Be 'Skipped' }
    }

    It 'expands {GuildaData} in values and copies branding files' {
        $null = Invoke-Base
        $script:Reg['HKCU|Control Panel\Desktop|Wallpaper'].Value | Should -Be "$GuildaData\branding\wallpaper.jpg"
        "$GuildaData\branding\wallpaper.jpg" | Should -Exist
    }

    It 'reports an optional feature that does not exist on this build as NotApplicable' {
        $script:Features.Remove('Recall')
        $r = Invoke-Base
        ($r | Where-Object Id -EQ 'ai.recall-component').Action | Should -Be 'NotApplicable'
    }

    It 'keeps going when one setting fails' {
        Mock -ModuleName Guilda.Provision Set-GuildaRegistryValue {
            if ($Name -eq 'AllowTelemetry') { throw 'Access denied' }
            $script:Reg["$Root|$Path|$Name"] = @{ Kind = $Kind; Value = $Value }
        }
        $r = Invoke-Base
        ($r | Where-Object Id -EQ 'privacy.diagnostic-data').Action | Should -Be 'Failed'
        ($r | Where-Object Id -EQ 'privacy.advertising-id').Action | Should -Be 'Changed'
        $script:Dismounts | Should -Be 1
    }

    It 'fails a write that does not stick (verification)' {
        Mock -ModuleName Guilda.Provision Set-GuildaRegistryValue { }
        $r = Invoke-Base
        ($r | Where-Object Id -EQ 'privacy.widgets').Action | Should -Be 'Failed'
        ($r | Where-Object Id -EQ 'privacy.widgets').Message | Should -BeLike '*Verification failed*'
    }

    It 'treats a value with the wrong kind as a change' {
        $script:Reg['HKLM|SOFTWARE\Policies\Microsoft\Dsh|AllowNewsAndInterests'] = @{ Kind = 'String'; Value = '0' }
        $r = Invoke-Base -Mode Test
        ($r | Where-Object Id -EQ 'privacy.widgets').Action | Should -Be 'WouldChange'
    }
}

Describe 'Undo-GuildaProvisionRun' {
    BeforeEach {
        Initialize-FakeSystem
        $script:StateRoot = Join-Path $TestDrive "state-$([guid]::NewGuid())"
        $script:GuildaData = Join-Path $TestDrive "data-$([guid]::NewGuid())"
        # Pre-existing state that the run will overwrite.
        $script:Reg['HKLM|SOFTWARE\Microsoft\Windows\CurrentVersion\OEMInformation|Manufacturer'] = @{ Kind = 'String'; Value = 'Contoso PCs' }
        $script:Reg['HKCU|Control Panel\Desktop|Wallpaper'] = @{ Kind = 'String'; Value = 'C:\Windows\Web\Wallpaper\Windows\img0.jpg' }
        New-Item -ItemType Directory "$GuildaData\branding" -Force | Out-Null
        'old icon' | Set-Content "$GuildaData\branding\guilda.ico"
    }

    It 'restores previous values, removes new ones and reports Appx as irreversible' {
        $null = Invoke-Base
        $runId = (Get-GuildaProvisionRun -StateRoot $StateRoot | Select-Object -First 1).runId
        $u = Undo-GuildaProvisionRun -StateRoot $StateRoot -RunId $runId -Confirm:$false

        $script:Reg['HKLM|SOFTWARE\Microsoft\Windows\CurrentVersion\OEMInformation|Manufacturer'].Value | Should -Be 'Contoso PCs'
        $script:Reg['HKCU|Control Panel\Desktop|Wallpaper'].Value | Should -Be 'C:\Windows\Web\Wallpaper\Windows\img0.jpg'
        $script:Reg.ContainsKey('HKLM|SOFTWARE\Policies\Microsoft\Dsh|AllowNewsAndInterests') | Should -BeFalse
        $script:Reg.ContainsKey('HKDU|SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced|HideFileExt') | Should -BeFalse
        $script:Features['Recall'] | Should -Be 'Enabled'
        $script:Languages['ca-ES'] | Should -BeFalse
        $script:Languages['es-ES'] | Should -BeTrue
        Get-Content "$GuildaData\branding\guilda.ico" | Should -Be 'old icon'
        "$GuildaData\branding\wallpaper.jpg" | Should -Not -Exist
        ($u | Where-Object Id -EQ 'ai.copilot-app').Action | Should -Be 'Irreversible'
        @($u | Where-Object Action -EQ 'Failed') | Should -HaveCount 0
    }

    It 'marks the run as undone and refuses to undo it twice' {
        $null = Invoke-Base
        $runId = (Get-GuildaProvisionRun -StateRoot $StateRoot | Select-Object -First 1).runId
        $null = Undo-GuildaProvisionRun -StateRoot $StateRoot -RunId $runId -Confirm:$false
        (Get-GuildaProvisionRun -StateRoot $StateRoot -RunId $runId).undone | Should -BeTrue
        { Undo-GuildaProvisionRun -StateRoot $StateRoot -RunId $runId -Confirm:$false } | Should -Throw '*already undone*'
    }

    It 'does nothing with -WhatIf' {
        $null = Invoke-Base
        $runId = (Get-GuildaProvisionRun -StateRoot $StateRoot | Select-Object -First 1).runId
        Undo-GuildaProvisionRun -StateRoot $StateRoot -RunId $runId -WhatIf
        $script:Reg['HKLM|SOFTWARE\Microsoft\Windows\CurrentVersion\OEMInformation|Manufacturer'].Value | Should -Be 'GuildaOS (customization layer for Windows 11)'
    }
}

Describe 'ConvertTo-GuildaEditionFamily' {
    It 'maps <id> to <family>' -ForEach @(
        @{ id = 'Professional'; family = 'Pro' }, @{ id = 'ProfessionalWorkstation'; family = 'Pro' }
        @{ id = 'Enterprise'; family = 'Enterprise' }, @{ id = 'EnterpriseEval'; family = 'Enterprise' }, @{ id = 'IoTEnterpriseS'; family = 'Enterprise' }
        @{ id = 'Education'; family = 'Education' }, @{ id = 'Core'; family = 'Home' }
    ) {
        ConvertTo-GuildaEditionFamily -EditionId $id | Should -Be $family
    }
    It 'refuses unknown editions' { { ConvertTo-GuildaEditionFamily -EditionId 'Starter' } | Should -Throw }
}
