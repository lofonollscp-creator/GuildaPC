# SPDX-License-Identifier: GPL-3.0-or-later
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.6.0' }

# Local packages (W9, ADR-0018): the validator, the forbidden-code scan, loading a package as a
# provisioning definition, and the engine's PowerShellModule setting. Nothing here runs package code.

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
    $env:GUILDA_LOG_DIR = Join-Path ([IO.Path]::GetTempPath()) "guilda-test-logs-$([guid]::NewGuid())"
    Import-Module (Join-Path $RepoRoot 'provisioning/modules/Guilda.Provision/Guilda.Provision.psm1') -Force
    Import-Module (Join-Path $RepoRoot 'provisioning/local/Guilda.LocalPackage.psm1') -Force
    $script:ProfilesRoot = Join-Path $RepoRoot 'provisioning/profiles'

    # Writes a package folder under $TestDrive and returns its path. -Package is the package.psd1 text.
    function script:Get-TestPackage {
        param(
            [string]$Name = 'Guilda.Local.MyTools',
            [string]$Package,
            [string]$Module = "function Get-Greeting { 'hello' }`nExport-ModuleMember -Function Get-Greeting`n",
            [hashtable]$Extra = @{}
        )
        $root = Join-Path $TestDrive "pkg-$([guid]::NewGuid())"
        $dir = Join-Path $root $Name
        New-Item -ItemType Directory -Path (Join-Path $dir 'files') -Force | Out-Null
        if (-not $Package) {
            $Package = @"
@{
    Name        = '$Name'
    Version     = '1.0.0'
    Description = 'Test package'
    Settings    = @(
        @{ Id = 'local.mytools.note'; Type = 'File'; Description = 'A note'; Source = 'files/note.txt'; Destination = '{GuildaData}\local\note.txt' }
    )
}
"@
        }
        Set-Content -LiteralPath (Join-Path $dir 'package.psd1') -Value $Package
        'note' | Set-Content -LiteralPath (Join-Path $dir 'files/note.txt')
        if ($Module) { Set-Content -LiteralPath (Join-Path $dir "$Name.psm1") -Value $Module }
        foreach ($k in $Extra.Keys) {
            $p = Join-Path $dir $k
            New-Item -ItemType Directory -Path (Split-Path $p) -Force | Out-Null
            Set-Content -LiteralPath $p -Value $Extra[$k]
        }
        $dir
    }
    function script:Get-Problem { param([string]$Dir) (Test-GuildaLocalPackage -Path $Dir -Analyzer Skip -ProfilesRoot $ProfilesRoot).Problems }
}

AfterAll {
    if ($env:GUILDA_LOG_DIR -and (Test-Path $env:GUILDA_LOG_DIR)) { Remove-Item $env:GUILDA_LOG_DIR -Recurse -Force }
}

Describe 'Test-GuildaLocalPackageName' {
    It 'accepts <n>' -ForEach @(@{ n = 'Guilda.Local.MyTools' }, @{ n = 'Guilda.Local.Ab' }, @{ n = 'Guilda.Local.Tools2' }) {
        Test-GuildaLocalPackageName $n | Should -BeTrue
    }
    It 'refuses <n>' -ForEach @(
        @{ n = 'Guilda.Local.myTools' }, @{ n = 'Guilda.Local.A' }, @{ n = 'Guilda.Provision' }, @{ n = 'guilda.local.MyTools' }
        @{ n = 'Guilda.Local.My-Tools' }, @{ n = 'Guilda.Local.My.Tools' }, @{ n = '' }, @{ n = 'Guilda.Local.MyTools\..\x' }
    ) {
        Test-GuildaLocalPackageName $n | Should -BeFalse
    }
}

Describe 'Find-GuildaForbiddenCode' {
    It 'finds nothing in ordinary code' {
        $code = @'
function Get-DiskReport {
    [CmdletBinding()] param([string]$Drive = 'C')
    $v = Get-Volume -DriveLetter $Drive
    [pscustomobject]@{ Drive = $Drive; FreeGB = [math]::Round($v.SizeRemaining / 1GB, 1) }
}
Get-ChildItem $HOME | ForEach-Object { $_.Name }
& { 'a script block is fine' }
Start-Process notepad.exe
'@
        Find-GuildaForbiddenCode -Text $code | Should -BeNullOrEmpty
    }

    It 'flags <case>' -ForEach @(
        @{ case = 'Set-MpPreference'; code = 'Set-MpPreference -DisableRealtimeMonitoring $true'; rule = 'forbidden-command' }
        @{ case = 'a module-qualified name'; code = 'Defender\Set-MpPreference -X 1'; rule = 'forbidden-command' }
        @{ case = 'a path to an exe'; code = 'C:\Windows\System32\bcdedit.exe /set x'; rule = 'forbidden-command' }
        @{ case = 'mixed case'; code = 'InVoKe-ExPrEsSiOn "1"'; rule = 'forbidden-command' }
        @{ case = 'an alias'; code = 'iex "1"'; rule = 'forbidden-command' }
        @{ case = 'a download'; code = 'Invoke-WebRequest https://example.invalid/x.ps1'; rule = 'forbidden-command' }
        @{ case = 'another interpreter'; code = 'cmd /c dir'; rule = 'forbidden-command' }
        @{ case = 'reg.exe'; code = 'reg add HKLM\X'; rule = 'forbidden-command' }
        @{ case = 'icacls'; code = 'icacls C:\x /grant Everyone:F'; rule = 'forbidden-command' }
        @{ case = 'a computed command name'; code = '$c = "Inv" + "oke-Expression"; & $c "1"'; rule = 'dynamic-invocation' }
        @{ case = 'dot-sourcing a variable'; code = '. $path'; rule = 'dynamic-invocation' }
        @{ case = '$ExecutionContext'; code = '$ExecutionContext.InvokeCommand.InvokeScript("1")'; rule = 'dynamic-invocation' }
        @{ case = 'RunAs'; code = 'Start-Process pwsh -Verb RunAs'; rule = 'elevation' }
        @{ case = 'an abbreviated -Verb'; code = 'saps notepad -Ve RunAs'; rule = 'elevation' }
        @{ case = 'Add-Type via a type'; code = '[System.Reflection.Assembly]::Load($bytes)'; rule = 'forbidden-type' }
        @{ case = '[scriptblock]::Create'; code = '[scriptblock]::Create("1").Invoke()'; rule = 'forbidden-type' }
        @{ case = '[powershell]::Create'; code = '[powershell]::Create().AddScript("1").Invoke()'; rule = 'forbidden-type' }
        @{ case = 'the registry API'; code = '[Microsoft.Win32.Registry]::LocalMachine'; rule = 'forbidden-type' }
        @{ case = 'a Process'; code = '[Diagnostics.Process]::Start("cmd")'; rule = 'forbidden-type' }
        @{ case = 'a type constraint'; code = 'function f { param([System.Net.WebClient]$c) }'; rule = 'forbidden-type' }
        @{ case = 'a protected registry area'; code = 'Set-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender" -Name X -Value 1'; rule = 'forbidden-text' }
        @{ case = 'UAC'; code = '$n = "EnableLUA"'; rule = 'forbidden-text' }
        @{ case = 'its own policy'; code = 'Get-Item "HKLM:\SOFTWARE\Policies\GuildaOS"'; rule = 'forbidden-text' }
        @{ case = 'an expandable string'; code = '$x = "$HOME\GuildaPrivSvc"'; rule = 'forbidden-text' }
        @{ case = 'a syntax error'; code = 'function f {'; rule = 'syntax' }
    ) {
        $found = @(Find-GuildaForbiddenCode -Text $code)
        $found.Rule | Should -Contain $rule
    }

    It 'reports the line and each finding once' {
        $found = @(Find-GuildaForbiddenCode -Text "'ok'`n`$a = `"x `$(`'EnableLUA`') y`"")
        $found | Should -HaveCount 1
        $found[0].Line | Should -Be 2
    }

    It 'never runs the code' {
        $marker = Join-Path $TestDrive 'ran.txt'
        $null = Find-GuildaForbiddenCode -Text "Set-Content '$marker' 'x'"
        $marker | Should -Not -Exist
    }
}

Describe 'Test-GuildaLocalPackage' {
    It 'accepts a valid package and lists its files with hashes' {
        $r = Test-GuildaLocalPackage -Path (Get-TestPackage) -Analyzer Skip -ProfilesRoot $ProfilesRoot
        $r.Problems | Should -BeNullOrEmpty
        $r.Ok | Should -BeTrue
        $r.Name | Should -Be 'Guilda.Local.MyTools'
        $r.Version | Should -Be '1.0.0'
        $r.HasModule | Should -BeTrue
        @($r.Files.Path) | Should -Be @('files/note.txt', 'Guilda.Local.MyTools.psm1', 'package.psd1')
        $r.Files[0].Sha256 | Should -Match '^[0-9A-F]{64}$'
    }

    It 'accepts a package without a module, with a manifest and a README' {
        $dir = Get-TestPackage -Extra @{ 'README.md' = '# notes' }
        Remove-Item (Join-Path $dir 'Guilda.Local.MyTools.psm1')
        (Test-GuildaLocalPackage -Path $dir -Analyzer Skip -ProfilesRoot $ProfilesRoot).HasModule | Should -BeFalse
        Get-Problem $dir | Should -BeNullOrEmpty

        $dir = Get-TestPackage -Extra @{ 'Guilda.Local.MyTools.psd1' = "@{ RootModule = 'Guilda.Local.MyTools.psm1'; ModuleVersion = '1.0.0'; FunctionsToExport = @('Get-Greeting') }" }
        Get-Problem $dir | Should -BeNullOrEmpty
    }

    It 'refuses a folder that is not a package name' {
        $dir = Get-TestPackage -Name 'Guilda.Local.MyTools'
        $bad = Join-Path (Split-Path $dir) 'MyTools'
        Rename-Item $dir $bad
        @(Get-Problem $bad) -like '*Guilda.Local.MyTools*' | Should -Not -BeNullOrEmpty
    }

    It 'refuses <case>' -ForEach @(
        @{ case = 'a script under files'; extra = @{ 'files/run.ps1' = 'x' }; like = '*files/run.ps1*not allowed*' }
        @{ case = 'an executable'; extra = @{ 'files/tool.exe' = 'x' }; like = '*files/tool.exe*not allowed*' }
        @{ case = 'a file at the top'; extra = @{ 'install.cmd' = 'x' }; like = '*install.cmd*not allowed*' }
        @{ case = 'another folder'; extra = @{ 'bin/a.txt' = 'x' }; like = "*only a 'files' folder*" }
        @{ case = 'odd file names'; extra = @{ 'files/a b.txt' = 'x' }; like = '*letters, digits*' }
        @{ case = 'a manifest that loads more'; extra = @{ 'Guilda.Local.MyTools.psd1' = "@{ RootModule = 'Guilda.Local.MyTools.psm1'; ScriptsToProcess = @('x.ps1') }" }; like = '*ScriptsToProcess*' }
        @{ case = 'a manifest with another root module'; extra = @{ 'Guilda.Local.MyTools.psd1' = "@{ RootModule = 'Other.psm1' }" }; like = '*RootModule must be*' }
    ) {
        @(Get-Problem (Get-TestPackage -Extra $extra)) -like $like | Should -Not -BeNullOrEmpty
    }

    It 'refuses a manifest without the module' {
        $dir = Get-TestPackage -Extra @{ 'Guilda.Local.MyTools.psd1' = "@{ RootModule = 'Guilda.Local.MyTools.psm1' }" }
        Remove-Item (Join-Path $dir 'Guilda.Local.MyTools.psm1')
        @(Get-Problem $dir) -like '*psd1 without*' | Should -Not -BeNullOrEmpty
    }

    It 'refuses a module with forbidden code, naming the line' {
        $dir = Get-TestPackage -Module "function f { 'ok' }`nSet-MpPreference -DisableRealtimeMonitoring `$true"
        @(Get-Problem $dir) -like '*Guilda.Local.MyTools.psm1 line 2: forbidden-command: Set-MpPreference*' | Should -Not -BeNullOrEmpty
    }

    It 'refuses files that are too large' {
        $dir = Get-TestPackage
        $f = Join-Path $dir 'files/big.txt'
        [IO.File]::WriteAllBytes($f, [byte[]]::new(256KB + 1))
        @(Get-Problem $dir) -like '*files/big.txt: larger than 256 KiB*' | Should -Not -BeNullOrEmpty
    }

    It 'refuses package.psd1 problems: <case>' -ForEach @(
        @{ case = 'missing'; text = $null; like = '*package.psd1 is missing*' }
        @{ case = 'not data'; text = '@{ Name = (Get-Date) }'; like = '*package.psd1:*' }
        @{ case = 'an unknown key'; text = "@{ Name = 'Guilda.Local.MyTools'; Version = '1.0.0'; Description = 'x'; Run = 'x' }"; like = "*unknown key 'Run'*" }
        @{ case = 'another name'; text = "@{ Name = 'Guilda.Local.Other'; Version = '1.0.0'; Description = 'x' }"; like = '*Name must be*' }
        @{ case = 'a bad version'; text = "@{ Name = 'Guilda.Local.MyTools'; Version = 'v1'; Description = 'x' }"; like = '*Version must*' }
        @{ case = 'no description'; text = "@{ Name = 'Guilda.Local.MyTools'; Version = '1.0.0' }"; like = '*Description is required*' }
        @{ case = 'an unknown include'; text = "@{ Name = 'Guilda.Local.MyTools'; Version = '1.0.0'; Description = 'x'; Includes = @('nope') }"; like = "*unknown profile 'nope'*" }
        @{ case = 'an include escaping the folder'; text = "@{ Name = 'Guilda.Local.MyTools'; Version = '1.0.0'; Description = 'x'; Includes = @('../base') }"; like = '*unknown profile*' }
        @{ case = 'a setting with the wrong prefix'; text = "@{ Name = 'Guilda.Local.MyTools'; Version = '1.0.0'; Description = 'x'; Settings = @(@{ Id = 'privacy.mine'; Type = 'Registry'; Hive = 'User'; Path = 'Software\X'; Name = 'A'; Kind = 'DWord'; Value = 1; Description = 'x' }) }"; like = "*named 'local.mytools.<something>'*" }
        @{ case = 'a declared module setting'; text = "@{ Name = 'Guilda.Local.MyTools'; Version = '1.0.0'; Description = 'x'; Settings = @(@{ Id = 'local.mytools.m'; Type = 'PowerShellModule'; Name = 'Guilda.Local.MyTools'; SourceRoot = 'C:\x'; Description = 'x' }) }"; like = '*added automatically*' }
        @{ case = 'a file source outside files/'; text = "@{ Name = 'Guilda.Local.MyTools'; Version = '1.0.0'; Description = 'x'; Settings = @(@{ Id = 'local.mytools.f'; Type = 'File'; Source = 'package.psd1'; Destination = '{GuildaData}\x'; Description = 'x' }) }"; like = '*Source must be a file under files/*' }
        @{ case = 'a missing file source'; text = "@{ Name = 'Guilda.Local.MyTools'; Version = '1.0.0'; Description = 'x'; Settings = @(@{ Id = 'local.mytools.f'; Type = 'File'; Source = 'files/none.txt'; Destination = '{GuildaData}\x'; Description = 'x' }) }"; like = '*files/none.txt does not exist*' }
        @{ case = 'a protected registry value'; text = "@{ Name = 'Guilda.Local.MyTools'; Version = '1.0.0'; Description = 'x'; Settings = @(@{ Id = 'local.mytools.uac'; Type = 'Registry'; Hive = 'Machine'; Path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'; Name = 'EnableLUA'; Kind = 'DWord'; Value = 0; Description = 'x' }) }"; like = "*never changes 'EnableLUA'*" }
        @{ case = 'an invalid setting'; text = "@{ Name = 'Guilda.Local.MyTools'; Version = '1.0.0'; Description = 'x'; Settings = @(@{ Id = 'local.mytools.x'; Type = 'Script'; Description = 'x' }) }"; like = '*local.mytools.x*' }
    ) {
        $dir = Get-TestPackage
        if ($null -eq $text) { Remove-Item (Join-Path $dir 'package.psd1') } else { Set-Content (Join-Path $dir 'package.psd1') $text }
        @(Get-Problem $dir) -like $like | Should -Not -BeNullOrEmpty
    }

    It 'requires PSScriptAnalyzer with -Analyzer Require when it is missing' {
        Mock -ModuleName Guilda.LocalPackage Get-Module { $null } -ParameterFilter { $ListAvailable }
        $r = Test-GuildaLocalPackage -Path (Get-TestPackage) -Analyzer Require -ProfilesRoot $ProfilesRoot
        $r.Ok | Should -BeFalse
        @($r.Problems) -like '*PSScriptAnalyzer is not installed*' | Should -Not -BeNullOrEmpty
        (Test-GuildaLocalPackage -Path (Get-TestPackage) -Analyzer IfAvailable -ProfilesRoot $ProfilesRoot).Ok | Should -BeTrue
    }

    It 'prints JSON and sets the exit code in the CLI wrapper' {
        $script = Join-Path $RepoRoot 'provisioning/local/Test-GuildaLocalPackage.ps1'
        $pwsh = (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source
        $good = & $pwsh -NoProfile -NonInteractive -File $script -Path (Get-TestPackage) -Analyzer Skip -Json
        $LASTEXITCODE | Should -Be 0
        ($good | ConvertFrom-Json).Ok | Should -BeTrue
        $bad = & $pwsh -NoProfile -NonInteractive -File $script -Path (Get-TestPackage -Module 'iex "1"') -Analyzer Skip -Json
        $LASTEXITCODE | Should -Be 1
        @(($bad | ConvertFrom-Json).Problems) -like '*forbidden-command*' | Should -Not -BeNullOrEmpty
    }
}

Describe 'Get-GuildaLocalPackage' {
    It 'loads settings with the package as source root and adds the module setting' {
        $dir = Get-TestPackage
        $def = Get-GuildaLocalPackage -Name 'Guilda.Local.MyTools' -LocalRoot (Split-Path $dir) -ProfilesRoot $ProfilesRoot -Analyzer Skip
        $def.Name | Should -Be 'Guilda.Local.MyTools'
        $def.Version | Should -Be '1.0.0'
        $file = $def.Settings | Where-Object Id -EQ 'local.mytools.note'
        $file.SourceRoot | Should -Be $dir
        $mod = $def.Settings | Where-Object Type -EQ 'PowerShellModule'
        $mod.Id | Should -Be 'local.mytools.module'
        $mod.Name | Should -Be 'Guilda.Local.MyTools'
        foreach ($s in $def.Settings) { { Test-GuildaSettingDefinition -Setting $s -Source test } | Should -Not -Throw }
    }

    It 'replaces an included setting listed in Overrides, in place' {
        $pkg = @"
@{
    Name = 'Guilda.Local.MyTools'; Version = '1.2.0'; Description = 'Base with full diagnostics'
    Includes = @('base'); Overrides = @('privacy.diagnostic-data')
    Settings = @(
        @{ Id = 'privacy.diagnostic-data'; Type = 'Registry'; Hive = 'Machine'; Path = 'SOFTWARE\Policies\Microsoft\Windows\DataCollection'
           Name = 'AllowTelemetry'; Kind = 'DWord'; Value = 3; Description = 'Optional diagnostic data (owner choice).' }
    )
}
"@
        $dir = Get-TestPackage -Package $pkg -Module ''
        $base = Get-GuildaProfile -Name base -ProfilesRoot $ProfilesRoot
        $def = Get-GuildaLocalPackage -Name 'Guilda.Local.MyTools' -LocalRoot (Split-Path $dir) -ProfilesRoot $ProfilesRoot -Analyzer Skip
        @($def.Settings).Count | Should -Be @($base.Settings).Count
        $index = [array]::IndexOf(@($base.Settings.Id), 'privacy.diagnostic-data')
        $def.Settings[$index].Value | Should -Be 3
        $def.Overridden | Should -Be @('privacy.diagnostic-data')
        @($def.OverrideDiff) | Should -HaveCount 1
        $o = $def.OverrideDiff[0]
        $o.Shipped | Should -BeLike '*Value=1*'
        $o.Local | Should -BeLike '*Value=3*'
        $o.Local | Should -Not -BeLike '*Description*'
        @($def.Settings | Where-Object Type -EQ 'PowerShellModule') | Should -HaveCount 0
    }

    It 'refuses an override of a setting no included profile has' {
        $pkg = "@{ Name = 'Guilda.Local.MyTools'; Version = '1.0.0'; Description = 'x'; Includes = @('base'); Overrides = @('nope.nothing')
            Settings = @(@{ Id = 'nope.nothing'; Type = 'Registry'; Hive = 'User'; Path = 'Software\X'; Name = 'A'; Kind = 'DWord'; Value = 1; Description = 'x' }) }"
        $dir = Get-TestPackage -Package $pkg
        { Get-GuildaLocalPackage -Name 'Guilda.Local.MyTools' -LocalRoot (Split-Path $dir) -ProfilesRoot $ProfilesRoot -Analyzer Skip } | Should -Throw '*no included profile has*'
    }

    It 'refuses an invalid package or name' {
        $dir = Get-TestPackage -Module 'Invoke-Expression "1"'
        { Get-GuildaLocalPackage -Name 'Guilda.Local.MyTools' -LocalRoot (Split-Path $dir) -ProfilesRoot $ProfilesRoot -Analyzer Skip } | Should -Throw '*not valid*forbidden-command*'
        { Get-GuildaLocalPackage -Name '..\base' -LocalRoot $TestDrive -Analyzer Skip } | Should -Throw '*not a local package name*'
    }
}

Describe 'PowerShellModule settings in the engine' {
    BeforeEach {
        $script:StateRoot = Join-Path $TestDrive "state-$([guid]::NewGuid())"
        $script:GuildaData = Join-Path $TestDrive "data-$([guid]::NewGuid())"
        $script:ModulesRoot = Join-Path $TestDrive "modules-$([guid]::NewGuid())"
        $script:Dir = Get-TestPackage -Extra @{ 'Guilda.Local.MyTools.psd1' = "@{ RootModule = 'Guilda.Local.MyTools.psm1'; ModuleVersion = '1.0.0' }" }
        $script:Def = Get-GuildaLocalPackage -Name 'Guilda.Local.MyTools' -LocalRoot (Split-Path $Dir) -ProfilesRoot $ProfilesRoot -Analyzer Skip
        function script:Invoke-Local {
            param([string]$Mode = 'Apply')
            Invoke-GuildaProfile -Definition $script:Def -Mode $Mode -Edition Pro -UserTargets @() -StateRoot $script:StateRoot `
                -ProvisioningRoot (Join-Path $RepoRoot 'provisioning') -GuildaData $script:GuildaData -ModulesRoot $script:ModulesRoot
        }
    }

    It 'previews, installs, is idempotent and copies only the module files' {
        (Invoke-Local -Mode Test | Where-Object Id -EQ 'local.mytools.module').Action | Should -Be 'WouldChange'
        Join-Path $ModulesRoot 'Guilda.Local.MyTools' | Should -Not -Exist

        $r = Invoke-Local
        ($r | Where-Object Id -EQ 'local.mytools.module').Action | Should -Be 'Changed'
        ($r | Where-Object Id -EQ 'local.mytools.note').Action | Should -Be 'Changed'
        Get-Content (Join-Path $GuildaData 'local/note.txt') | Should -Be 'note'
        @(Get-ChildItem (Join-Path $ModulesRoot 'Guilda.Local.MyTools') | Sort-Object Name).Name | Should -Be @('Guilda.Local.MyTools.psd1', 'Guilda.Local.MyTools.psm1')

        @(Invoke-Local | Where-Object Action -EQ 'Changed') | Should -HaveCount 0
    }

    It 'updates a changed module, removes a dropped manifest and undoes back to the previous version' {
        $null = Invoke-Local
        $firstRun = (Get-GuildaProvisionRun -StateRoot $StateRoot | Select-Object -First 1).runId
        $installed = Join-Path $ModulesRoot 'Guilda.Local.MyTools'
        "function Get-Greeting { 'hi v2' }" | Set-Content (Join-Path $Dir 'Guilda.Local.MyTools.psm1')
        Remove-Item (Join-Path $Dir 'Guilda.Local.MyTools.psd1')
        $r = Invoke-Local
        ($r | Where-Object Id -EQ 'local.mytools.module').Action | Should -Be 'Changed'
        Get-Content (Join-Path $installed 'Guilda.Local.MyTools.psm1') | Should -Be "function Get-Greeting { 'hi v2' }"
        Join-Path $installed 'Guilda.Local.MyTools.psd1' | Should -Not -Exist

        # Two runs can start in the same second: take the one that is not the first.
        $runId = (Get-GuildaProvisionRun -StateRoot $StateRoot | Where-Object runId -NE $firstRun).runId
        $u = Undo-GuildaProvisionRun -StateRoot $StateRoot -RunId $runId -Confirm:$false
        @($u | Where-Object Action -EQ 'Failed') | Should -HaveCount 0
        Get-Content -Raw (Join-Path $installed 'Guilda.Local.MyTools.psm1') | Should -BeLike "*'hello'*"
        Join-Path $installed 'Guilda.Local.MyTools.psd1' | Should -Exist
    }

    It 'undoes a first install by removing the module' {
        $null = Invoke-Local
        $runId = (Get-GuildaProvisionRun -StateRoot $StateRoot | Select-Object -First 1).runId
        $null = Undo-GuildaProvisionRun -StateRoot $StateRoot -RunId $runId -Confirm:$false
        Join-Path $ModulesRoot 'Guilda.Local.MyTools' | Should -Not -Exist
        Join-Path $GuildaData 'local/note.txt' | Should -Not -Exist
    }

    It 'refuses module settings that are not local packages' {
        { Test-GuildaSettingDefinition -Setting @{ Id = 'x.mod'; Type = 'PowerShellModule'; Name = 'Microsoft.PowerShell.Utility'; SourceRoot = 'C:\x'; Description = 'x' } -Source t } |
            Should -Throw '*only local package modules*'
    }
}

Describe 'Export-GuildaMachineProfile (W11)' {
    BeforeAll {
        $script:ExportJson = Join-Path $TestDrive 'winget-export.json'
        @{
            Sources = @(
                @{ SourceDetails = @{ Name = 'winget' }; Packages = @(
                        @{ PackageIdentifier = 'Brave.Brave' }, @{ PackageIdentifier = 'Valve.Steam' }, @{ PackageIdentifier = 'Notepad++.Notepad++' },
                        @{ PackageIdentifier = 'Valve.Steam' }, @{ PackageIdentifier = 'bad id;rm' }) }
                @{ SourceDetails = @{ Name = 'msstore' }; Packages = @(@{ PackageIdentifier = '9NBLGGH4NNS1' }) }
            )
        } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $ExportJson
    }
    It 'reads only winget ids, unique and sorted, and drops odd ones' {
        Get-GuildaWinGetExportId -Path $ExportJson | Should -Be @('Brave.Brave', 'Notepad++.Notepad++', 'Valve.Steam')
    }
    It 'writes a package that leaves out what the included profile already installs, and passes the checks' {
        $out = Join-Path $TestDrive 'repo'
        $r = & (Join-Path $RepoRoot 'provisioning/local/Export-GuildaMachineProfile.ps1') -Name Oficina -Includes standard -WinGetExport $ExportJson -OutDirectory $out -Description 'Office PCs'
        $r.Package | Should -Be 'Guilda.Local.Oficina'
        $r.Applications | Should -Be 2
        $text = Get-Content -Raw (Join-Path $out 'Guilda.Local.Oficina/package.psd1')
        $text | Should -Not -BeLike "*PackageId = 'Brave.Brave'*"
        $text | Should -BeLike "*Id = 'local.oficina.app.notepad--.notepad'*"
        (Test-GuildaLocalPackage -Path (Join-Path $out 'Guilda.Local.Oficina') -Analyzer Skip).Ok | Should -BeTrue
        $def = Get-GuildaLocalPackage -Name Guilda.Local.Oficina -LocalRoot $out -ProfilesRoot (Join-Path $RepoRoot 'provisioning/profiles') -Analyzer Skip
        @($def.Settings.Id) | Should -Contain 'local.oficina.app.valve.steam'
        @($def.Settings.Id) | Should -Contain 'web.brave'
        { & (Join-Path $RepoRoot 'provisioning/local/Export-GuildaMachineProfile.ps1') -Name Oficina -WinGetExport $ExportJson -OutDirectory $out } | Should -Throw '*already exists*'
    }
    It '-WhatIf writes nothing' {
        $out = Join-Path $TestDrive 'whatif'
        $null = & (Join-Path $RepoRoot 'provisioning/local/Export-GuildaMachineProfile.ps1') -Name Casa -WinGetExport $ExportJson -OutDirectory $out -WhatIf 6>$null
        Test-Path $out | Should -BeFalse
    }
}
