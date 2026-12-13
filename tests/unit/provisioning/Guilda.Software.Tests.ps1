# SPDX-License-Identifier: GPL-3.0-or-later
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.6.0' }

# W2 software profiles (essentials, web, office, dev, full) against in-memory fakes of winget,
# Click-to-Run, WSL, the registry and optional features.

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
    $env:GUILDA_LOG_DIR = Join-Path ([IO.Path]::GetTempPath()) "guilda-test-logs-$([guid]::NewGuid())"
    Import-Module (Join-Path $RepoRoot 'provisioning/modules/Guilda.Provision/Guilda.Provision.psm1') -Force
    $script:ProfilesRoot = Join-Path $RepoRoot 'provisioning/profiles'
    $script:ProvisioningRoot = Join-Path $RepoRoot 'provisioning'

    function script:Initialize-FakeSoftware {
        $script:Reg = @{}
        $script:Features = @{ 'Containers-DisposableClientVM' = 'Disabled'; 'VirtualMachinePlatform' = 'Disabled'; 'Microsoft-Hyper-V-All' = 'Disabled'; 'Recall' = 'Disabled' }
        $script:Packages = @{ 'Git.Git' = '2.47.0' }   # pre-installed by the user
        $script:Office = @()
        $script:Wsl = @()
        $script:Installs = [System.Collections.Generic.List[hashtable]]::new()

        Mock -ModuleName Guilda.Provision Get-GuildaRegistryValue {
            $k = "$Root|$Path|$Name"
            if ($script:Reg.ContainsKey($k)) { [pscustomobject]@{ Exists = $true; Kind = $script:Reg[$k].Kind; Value = $script:Reg[$k].Value } }
            else { [pscustomobject]@{ Exists = $false; Kind = $null; Value = $null } }
        }
        Mock -ModuleName Guilda.Provision Set-GuildaRegistryValue { $script:Reg["$Root|$Path|$Name"] = @{ Kind = $Kind; Value = $Value } }
        Mock -ModuleName Guilda.Provision Remove-GuildaRegistryValue { $script:Reg.Remove("$Root|$Path|$Name") }
        Mock -ModuleName Guilda.Provision Export-GuildaRegistryKey { $true }
        Mock -ModuleName Guilda.Provision Mount-GuildaDefaultUserHive { }
        Mock -ModuleName Guilda.Provision Dismount-GuildaDefaultUserHive { }
        Mock -ModuleName Guilda.Provision Get-GuildaAppxState { [pscustomobject]@{ Installed = $false; Provisioned = $false } }
        Mock -ModuleName Guilda.Provision Remove-GuildaAppx { }
        Mock -ModuleName Guilda.Provision Test-GuildaLanguageInstalled { $true }
        Mock -ModuleName Guilda.Provision Set-GuildaLanguagePack { }
        Mock -ModuleName Guilda.Provision Get-GuildaOptionalFeatureState { if ($script:Features.ContainsKey($FeatureName)) { $script:Features[$FeatureName] } else { 'Absent' } }
        Mock -ModuleName Guilda.Provision Set-GuildaOptionalFeatureState { $script:Features[$FeatureName] = $State }

        Mock -ModuleName Guilda.Provision Get-GuildaWinGetPackageState {
            if ($script:Packages.ContainsKey($PackageId)) { [pscustomobject]@{ Installed = $true; Version = $script:Packages[$PackageId] } }
            else { [pscustomobject]@{ Installed = $false; Version = $null } }
        }
        Mock -ModuleName Guilda.Provision Install-GuildaWinGetPackage {
            $script:Installs.Add(@{ Id = $PackageId; Source = $Source; Scope = $Scope; Version = $Version })
            $script:Packages[$PackageId] = '1.0'
            $false
        }
        Mock -ModuleName Guilda.Provision Uninstall-GuildaWinGetPackage { $script:Packages.Remove($PackageId) }
        Mock -ModuleName Guilda.Provision Get-GuildaOfficeState { [pscustomobject]@{ ProductIds = @($script:Office); Version = $null; Channel = $null } }
        Mock -ModuleName Guilda.Provision Get-GuildaOfficeSetup { Join-Path $Directory 'setup.exe' }
        Mock -ModuleName Guilda.Provision Invoke-GuildaOfficeSetup {
            [xml]$x = Get-Content -LiteralPath $ConfigurationPath -Raw
            if ($x.Configuration.SelectSingleNode('Remove')) { $script:Office = @() }
            else { $script:Office = @($x.Configuration.Add.Product.ID) }
        }
        Mock -ModuleName Guilda.Provision Get-GuildaWslDistribution { @($script:Wsl) }
        Mock -ModuleName Guilda.Provision Install-GuildaWslDistribution { $script:Wsl += $Distribution }
    }

    function script:Invoke-Software {
        param([string]$Name = 'full', [string]$Mode = 'Apply', [string]$Edition = 'Enterprise', [string[]]$IncludeOptional = @())
        $def = Get-GuildaProfile -Name $Name -ProfilesRoot $ProfilesRoot
        Invoke-GuildaProfile -Definition $def -Mode $Mode -Edition $Edition -StateRoot $script:StateRoot -ProvisioningRoot $ProvisioningRoot `
            -GuildaData $script:GuildaData -IncludeOptional $IncludeOptional
    }
}

AfterAll {
    if (Test-Path $env:GUILDA_LOG_DIR) { Remove-Item $env:GUILDA_LOG_DIR -Recurse -Force }
    Remove-Item Env:GUILDA_LOG_DIR -ErrorAction SilentlyContinue
}

Describe 'software profile definitions' {
    It '<_> loads and validates' -ForEach @('essentials', 'web', 'office', 'dev', 'full', 'lite', 'standard', 'maintenance', 'business', 'gaming') {
        $p = Get-GuildaProfile -Name $_ -ProfilesRoot $ProfilesRoot
        @($p.Settings).Count | Should -BeGreaterThan 0
    }
    It 'full contains base and every software profile, without duplicates' {
        $p = Get-GuildaProfile -Name full -ProfilesRoot $ProfilesRoot
        $ids = @($p.Settings.Id)
        foreach ($id in 'privacy.diagnostic-data', 'essentials.git', 'web.brave', 'office.m365-apps', 'dev.vscode') { $ids | Should -Contain $id }
        @($p.Settings | Group-Object { if ($_.Type -eq 'WinGetPackage') { $_.PackageId } else { $_.Id } } | Where-Object Count -GT 1) | Should -HaveCount 0
    }
    It 'lite and standard include base, and standard leaves out the development tools' {
        $lite = @((Get-GuildaProfile -Name lite -ProfilesRoot $ProfilesRoot).Settings.Id)
        $std = @((Get-GuildaProfile -Name standard -ProfilesRoot $ProfilesRoot).Settings.Id)
        foreach ($id in 'privacy.diagnostic-data', 'essentials.git') { $lite | Should -Contain $id; $std | Should -Contain $id }
        $lite | Should -Not -Contain 'web.brave'
        foreach ($id in 'web.brave', 'office.m365-apps') { $std | Should -Contain $id }
        @($std | Where-Object { $_ -like 'dev.*' }) | Should -HaveCount 0
    }
    It 'contains what the owner asked for in W2' {
        $p = Get-GuildaProfile -Name full -ProfilesRoot $ProfilesRoot
        $pkgs = @($p.Settings | Where-Object Type -EQ 'WinGetPackage' | Where-Object { -not $_['Optional'] } | ForEach-Object PackageId)
        foreach ($id in 'Brave.Brave', 'Google.Chrome', 'Microsoft.VisualStudioCode', 'Anthropic.Claude', 'Anthropic.ClaudeCode') { $pkgs | Should -Contain $id }
        ($p.Settings | Where-Object Type -EQ 'OfficeC2R').ProductId | Should -Be 'O365ProPlusRetail'
    }
    It 'business and gaming build on the others, and every role profile includes maintenance' {
        $biz = Get-GuildaProfile -Name business -ProfilesRoot $ProfilesRoot
        $ids = @($biz.Settings.Id)
        foreach ($id in 'privacy.diagnostic-data', 'office.m365-apps', 'web.brave', 'maintenance.storage-sense', 'business.teams') { $ids | Should -Contain $id }
        $wu = @($biz.Settings | Where-Object { $_.Type -eq 'Registry' -and $_.Path -eq 'SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate' })
        ($wu | Where-Object { $_.Name -eq 'DeferFeatureUpdatesPeriodInDays' }).Value | Should -Be 30
        # One value per registry name: business must not fight base over the same setting.
        $wu | Group-Object Name | Where-Object Count -GT 1 | Should -BeNullOrEmpty
        foreach ($w in $wu) { $(if ($w -is [System.Collections.IDictionary]) { $w['Editions'] } else { $w.PSObject.Properties['Editions']?.Value }) | Should -Not -Contain 'Home' -Because 'Windows Update for Business needs Pro or higher' }
        $game = @((Get-GuildaProfile -Name gaming -ProfilesRoot $ProfilesRoot).Settings)
        ($game | Where-Object Id -EQ 'gaming.steam').PackageId | Should -Be 'Valve.Steam'
        @($game | Where-Object { $_.Id -like 'office.*' -or $_.Id -like 'dev.*' }) | Should -HaveCount 0
        foreach ($p in 'lite', 'standard', 'full', 'business', 'gaming') {
            @((Get-GuildaProfile -Name $p -ProfilesRoot $ProfilesRoot).Settings.Id) | Should -Contain 'maintenance.storage-sense' -Because $p
        }
    }
    It '<_> never sets the same registry value twice (included profiles must not fight)' -ForEach @('lite', 'standard', 'full', 'business', 'gaming') {
        $reg = @((Get-GuildaProfile -Name $_ -ProfilesRoot $ProfilesRoot).Settings | Where-Object { $_.Type -eq 'Registry' })
        $reg | Group-Object { "$($_.Hive)\$($_.Path)\$($_.Name)" } | Where-Object Count -GT 1 | ForEach-Object Name | Should -BeNullOrEmpty
    }
    It 'documents every setting for the didactic mode, in every role profile' {
        foreach ($s in @('full', 'business', 'gaming') | ForEach-Object { (Get-GuildaProfile -Name $_ -ProfilesRoot $ProfilesRoot).Settings }) {
            $s.ContainsKey('Explain') | Should -BeTrue -Because $s.Id
            $s.ContainsKey('Linux') | Should -BeTrue -Because $s.Id
        }
    }
    It 'never touches the protections on the "never" list' {
        $forbidden = 'Windows Defender', 'DisableAntiSpyware', 'EnableLUA', 'SmartScreen', 'EnableFirewall', 'BitLocker', 'FVE', 'DeviceGuard', 'HypervisorEnforcedCodeIntegrity', 'WindowsUpdate\DisableWindowsUpdateAccess', 'NoAutoUpdate'
        foreach ($s in @('full', 'business', 'gaming') | ForEach-Object { (Get-GuildaProfile -Name $_ -ProfilesRoot $ProfilesRoot).Settings } | Where-Object Type -EQ 'Registry') {
            foreach ($f in $forbidden) { "$($s.Path)\$($s.Name)".Contains($f, [StringComparison]::OrdinalIgnoreCase) | Should -BeFalse -Because "$($s.Id) must not touch $f" }
        }
    }
    It 'only uses the winget community source (no third-party sources)' {
        foreach ($s in (Get-GuildaProfile -Name full -ProfilesRoot $ProfilesRoot).Settings | Where-Object Type -EQ 'WinGetPackage') {
            ($s['Source'] ?? 'winget') | Should -Be 'winget' -Because $s.Id
        }
    }
    It 'turns VS Code telemetry off by machine policy' {
        $s = (Get-GuildaProfile -Name dev -ProfilesRoot $ProfilesRoot).Settings | Where-Object Id -EQ 'dev.vscode-telemetry-off'
        $s.Hive | Should -Be 'Machine'
        $s.Path | Should -Be 'SOFTWARE\Policies\Microsoft\VSCode'
        $s.Name | Should -Be 'TelemetryLevel'
        $s.Kind | Should -Be 'String'
        $s.Value | Should -Be 'off'
    }
}

Describe 'software setting validation' {
    BeforeEach { $script:Root = Join-Path $TestDrive ([guid]::NewGuid()); New-Item -ItemType Directory $Root | Out-Null }

    It 'rejects <case>' -ForEach @(
        @{ case = 'a bad package id'; s = "@{ Id = 'a.b'; Type = 'WinGetPackage'; Description = 'x'; PackageId = 'Foo; rm -rf' }"; err = '*PackageId*' }
        @{ case = 'an unknown source'; s = "@{ Id = 'a.b'; Type = 'WinGetPackage'; Description = 'x'; PackageId = 'A.B'; Source = 'chocolatey' }"; err = '*Source*' }
        @{ case = 'an unknown scope'; s = "@{ Id = 'a.b'; Type = 'WinGetPackage'; Description = 'x'; PackageId = 'A.B'; Scope = 'Global' }"; err = '*Scope*' }
        @{ case = 'shell characters in Custom'; s = "@{ Id = 'a.b'; Type = 'WinGetPackage'; Description = 'x'; PackageId = 'A.B'; Custom = '/S & calc' }"; err = '*Custom*' }
        @{ case = 'a non-boolean Optional'; s = "@{ Id = 'a.b'; Type = 'WinGetPackage'; Description = 'x'; PackageId = 'A.B'; Optional = 'yes' }"; err = '*Optional*' }
        @{ case = 'an unknown Office product'; s = "@{ Id = 'a.b'; Type = 'OfficeC2R'; Description = 'x'; ProductId = 'ProPlus2019Volume'; Languages = @('es-es') }"; err = '*ProductId*' }
        @{ case = 'an uppercase Office language'; s = "@{ Id = 'a.b'; Type = 'OfficeC2R'; Description = 'x'; ProductId = 'O365ProPlusRetail'; Languages = @('es-ES') }"; err = '*language*' }
        @{ case = 'an unknown Office app'; s = "@{ Id = 'a.b'; Type = 'OfficeC2R'; Description = 'x'; ProductId = 'O365ProPlusRetail'; Languages = @('es-es'); ExcludeApps = @('Paint') }"; err = '*ExcludeApp*' }
        @{ case = 'a bad WSL distribution'; s = "@{ Id = 'a.b'; Type = 'WslDistribution'; Description = 'x'; Distribution = '../Ubuntu' }"; err = '*Distribution*' }
    ) {
        "@{ Settings = @( $s ) }" | Set-Content (Join-Path $Root 'p.psd1')
        { Get-GuildaProfile -Name p -ProfilesRoot $Root } | Should -Throw $err
    }
}

Describe 'Get-GuildaOfficeConfigurationXml' {
    It 'builds a valid install configuration without keys or activation tricks' {
        [xml]$x = Get-GuildaOfficeConfigurationXml -ProductId O365ProPlusRetail -Languages es-es, en-us, ca-es -Channel Current -ExcludeApps Teams, Groove
        $x.Configuration.Add.OfficeClientEdition | Should -Be '64'
        $x.Configuration.Add.Channel | Should -Be 'Current'
        $x.Configuration.Add.Product.ID | Should -Be 'O365ProPlusRetail'
        @($x.Configuration.Add.Product.Language.ID) | Should -Be @('es-es', 'en-us', 'ca-es')
        @($x.Configuration.Add.Product.ExcludeApp.ID) | Should -Be @('Teams', 'Groove')
        $x.Configuration.Updates.Enabled | Should -Be 'TRUE'
        $x.Configuration.Display.Level | Should -Be 'None'
        $x.OuterXml | Should -Not -Match 'PIDKEY|KMS|AUTOACTIVATE|SharedComputerLicensing'
    }
    It 'builds a removal configuration' {
        [xml]$x = Get-GuildaOfficeConfigurationXml -ProductId O365ProPlusRetail -Languages es-es -Remove
        $x.Configuration.Remove.Product.ID | Should -Be 'O365ProPlusRetail'
        $x.Configuration.SelectSingleNode('Add') | Should -BeNullOrEmpty
    }
    It 'refuses unknown products' { { Get-GuildaOfficeConfigurationXml -ProductId 'Evil"/><x' -Languages es-es } | Should -Throw }
}

Describe 'Invoke-GuildaProfile with software' {
    BeforeEach {
        Initialize-FakeSoftware
        $script:StateRoot = Join-Path $TestDrive "state-$([guid]::NewGuid())"
        $script:GuildaData = Join-Path $TestDrive "data-$([guid]::NewGuid())"
    }

    It 'Test mode installs nothing' {
        $r = Invoke-Software -Mode Test
        ($r | Where-Object Id -EQ 'web.brave').Action | Should -Be 'WouldChange'
        ($r | Where-Object Id -EQ 'office.m365-apps').Action | Should -Be 'WouldChange'
        Should -Invoke -ModuleName Guilda.Provision Install-GuildaWinGetPackage -Times 0
        Should -Invoke -ModuleName Guilda.Provision Invoke-GuildaOfficeSetup -Times 0
        Should -Invoke -ModuleName Guilda.Provision Install-GuildaWslDistribution -Times 0
    }

    It 'installs the profile, journals it and is idempotent' {
        $first = Invoke-Software
        @($first | Where-Object Action -EQ 'Failed') | Should -HaveCount 0
        $script:Packages.ContainsKey('Brave.Brave') | Should -BeTrue
        $script:Packages.ContainsKey('Anthropic.Claude') | Should -BeTrue
        $script:Office | Should -Contain 'O365ProPlusRetail'
        $script:Wsl | Should -Contain 'Ubuntu-26.04'
        $script:Reg['HKLM|SOFTWARE\Policies\Microsoft\VSCode|TelemetryLevel'].Value | Should -Be 'off'
        $script:Reg['HKLM|SOFTWARE\Policies\BraveSoftware\Brave|BraveRewardsDisabled'].Value | Should -Be 1
        $script:Reg['HKCU|SOFTWARE\Policies\Microsoft\office\common\clienttelemetry|SendTelemetry'].Value | Should -Be 3
        "$GuildaData\office\configuration.xml" | Should -Exist

        $second = Invoke-Software
        @($second | Where-Object { $_.Action -in 'Changed', 'WouldChange', 'Failed' }) | Should -HaveCount 0
    }

    It 'leaves packages the user already had alone (any version)' {
        $r = Invoke-Software -Name essentials
        ($r | Where-Object Id -EQ 'essentials.git').Action | Should -Be 'NoChange'
        $script:Packages['Git.Git'] | Should -Be '2.47.0'
        $script:Installs.Id | Should -Not -Contain 'Git.Git'
    }

    It 'installs machine-wide by default and passes the profile scope' {
        $null = Invoke-Software -Name dev
        ($script:Installs | Where-Object { $_.Id -eq 'Microsoft.VisualStudioCode' }).Scope | Should -Be 'Machine'
        ($script:Installs | Where-Object { $_.Id -eq 'Anthropic.ClaudeCode' }).Scope | Should -Be 'Any'
        ($script:Installs | Where-Object { $_.Id -eq 'Microsoft.VisualStudioCode' }).Source | Should -Be 'winget'
    }

    It 'skips optional packages unless they are selected' {
        $r = Invoke-Software -Name office
        ($r | Where-Object Id -EQ 'office.libreoffice').Action | Should -Be 'Skipped'
        $script:Packages.ContainsKey('TheDocumentFoundation.LibreOffice') | Should -BeFalse

        $r = Invoke-Software -Name office -IncludeOptional office.libreoffice
        ($r | Where-Object Id -EQ 'office.libreoffice').Action | Should -Be 'Changed'
        ($r | Where-Object Id -EQ 'office.krita').Action | Should -Be 'Skipped'

        $r = Invoke-Software -Name office -IncludeOptional '*'
        ($r | Where-Object Id -EQ 'office.krita').Action | Should -Be 'Changed'
    }

    It 'skips Hyper-V and Windows Sandbox on Home' {
        $r = Invoke-Software -Name dev -Edition Home
        ($r | Where-Object Id -EQ 'dev.hyper-v').Action | Should -Be 'Skipped'
        ($r | Where-Object Id -EQ 'essentials.windows-sandbox').Action | Should -Be 'Skipped'
    }

    It 'reports a failed install and keeps going' {
        Mock -ModuleName Guilda.Provision Install-GuildaWinGetPackage {
            if ($PackageId -eq 'Google.Chrome') { throw 'winget install Google.Chrome failed: status InstallError' }
            $script:Packages[$PackageId] = '1.0'; $false
        }
        $r = Invoke-Software -Name web
        ($r | Where-Object Id -EQ 'web.chrome').Action | Should -Be 'Failed'
        ($r | Where-Object Id -EQ 'web.firefox').Action | Should -Be 'Changed'
    }

    It 'fails the Office setting when Click-to-Run does not register the product' {
        Mock -ModuleName Guilda.Provision Invoke-GuildaOfficeSetup { }
        $r = Invoke-Software -Name office
        ($r | Where-Object Id -EQ 'office.m365-apps').Action | Should -Be 'Failed'
        ($r | Where-Object Id -EQ 'office.m365-apps').Message | Should -BeLike '*not registered*'
    }
}

Describe 'Undo with software' {
    BeforeEach {
        Initialize-FakeSoftware
        $script:StateRoot = Join-Path $TestDrive "state-$([guid]::NewGuid())"
        $script:GuildaData = Join-Path $TestDrive "data-$([guid]::NewGuid())"
    }

    It 'uninstalls what it installed, removes Office, keeps pre-existing packages and WSL data' {
        $null = Invoke-Software
        $runId = (Get-GuildaProvisionRun -StateRoot $StateRoot | Select-Object -First 1).runId
        $u = Undo-GuildaProvisionRun -StateRoot $StateRoot -RunId $runId -Confirm:$false

        $script:Packages.ContainsKey('Brave.Brave') | Should -BeFalse
        $script:Packages.ContainsKey('Microsoft.VisualStudioCode') | Should -BeFalse
        $script:Packages['Git.Git'] | Should -Be '2.47.0'
        $script:Office | Should -HaveCount 0
        $script:Reg.ContainsKey('HKLM|SOFTWARE\Policies\Microsoft\VSCode|TelemetryLevel') | Should -BeFalse
        $script:Wsl | Should -Contain 'Ubuntu-26.04'
        ($u | Where-Object Id -EQ 'dev.wsl-ubuntu').Action | Should -Be 'Irreversible'
        ($u | Where-Object Id -EQ 'dev.wsl-ubuntu').Message | Should -BeLike '*wsl --unregister Ubuntu-26.04*'
        @($u | Where-Object Action -EQ 'Failed') | Should -HaveCount 0
    }
}

Describe 'Export-GuildaWinGetConfiguration' {
    It 'renders the winget packages of a profile as a DSC v3 document' {
        $def = Get-GuildaProfile -Name web -ProfilesRoot $ProfilesRoot
        $yaml = Export-GuildaWinGetConfiguration -Definition $def
        $yaml | Should -Match ([regex]::Escape('$schema: https://aka.ms/dsc/schemas/v3/bundled/config/document.json'))
        $yaml | Should -Match "type: Microsoft.WinGet/Package"
        $yaml | Should -Match "id: 'Brave.Brave'"
        $yaml | Should -Not -Match 'TorProject.TorBrowser'
        Export-GuildaWinGetConfiguration -Definition $def -IncludeOptional '*' | Should -Match 'TorProject.TorBrowser'
    }
    It 'renders an empty resource list for profiles without packages' {
        $def = Get-GuildaProfile -Name base -ProfilesRoot $ProfilesRoot
        Export-GuildaWinGetConfiguration -Definition $def | Should -Match 'resources: \[\]'
    }
}
