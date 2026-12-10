# SPDX-License-Identifier: GPL-3.0-or-later
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.6.0' }

# Releases (W10, ADR-0019): one version everywhere, the bundle and its manifest, and the checks the
# installer makes before it touches the system. Nothing here installs anything.

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
    Import-Module (Join-Path $RepoRoot 'tools/release/Guilda.Release.psm1') -Force
    Import-Module (Join-Path $RepoRoot 'tools/release/Guilda.Bundle.psm1') -Force

    # A copy of every version target (and VERSION, CHANGELOG) under a scratch root.
    function script:New-VersionRoot {
        $root = Join-Path $TestDrive "root-$([guid]::NewGuid().ToString('N'))"
        foreach ($rel in @((Get-GuildaVersionTarget).Path | Sort-Object -Unique) + 'VERSION', 'CHANGELOG.md') {
            $to = Join-Path $root $rel
            $null = New-Item -ItemType Directory -Path (Split-Path -Parent $to) -Force
            Copy-Item -LiteralPath (Join-Path $RepoRoot $rel) -Destination $to
        }
        $root
    }

    # Component folders as CI would hand them over.
    function script:New-FakeComponent {
        $c = Join-Path $TestDrive "components-$([guid]::NewGuid().ToString('N'))"
        $map = @{}
        foreach ($name in 'PrivSvc', 'Shell', 'Chat', 'Wheelhouse') {
            $dir = Join-Path $c $name
            $null = New-Item -ItemType Directory -Path $dir -Force
            $map[$name] = $dir
        }
        'exe' | Set-Content (Join-Path $map.PrivSvc 'GuildaPrivSvc.exe')
        'dll' | Set-Content (Join-Path $map.PrivSvc 'Guilda.PrivSvc.Core.dll')
        'pdb' | Set-Content (Join-Path $map.PrivSvc 'GuildaPrivSvc.pdb')
        'exe' | Set-Content (Join-Path $map.Shell 'GuildaShell.exe')
        'dll' | Set-Content (Join-Path $map.Shell 'Microsoft.WindowsAppRuntime.dll')
        'exe' | Set-Content (Join-Path $map.Chat 'guilda-chat.exe')
        'whl' | Set-Content (Join-Path $map.Wheelhouse 'guilda_cli-1.0.0rc1-py3-none-any.whl')
        '3.14' | Set-Content (Join-Path $map.Wheelhouse 'python-version.txt')
        $null = New-Item -ItemType Directory -Path (Join-Path $map.Wheelhouse '__pycache__') -Force
        'x' | Set-Content (Join-Path $map.Wheelhouse '__pycache__/x.pyc')
        $map
    }
}

Describe 'Release versions' {
    It 'accepts <v>' -ForEach @(@{ v = '1.0.0' }, @{ v = '1.0.0-rc.1' }, @{ v = '0.10.2-beta.3' }, @{ v = '2.1.0-alpha.12' }) {
        Test-GuildaReleaseVersion $v | Should -BeTrue
    }
    It 'refuses <v>' -ForEach @(@{ v = '1.0' }, @{ v = 'v1.0.0' }, @{ v = '1.0.0-rc1' }, @{ v = '1.0.0-RC.1' }, @{ v = '01.0.0' }, @{ v = '1.0.0-rc.0' }, @{ v = '1.0.0+build' }, @{ v = '' }) {
        Test-GuildaReleaseVersion $v | Should -BeFalse
    }
    It 'writes <v> as <f> = <out>' -ForEach @(
        @{ v = '1.0.0-rc.1'; f = 'SemVer'; out = '1.0.0-rc.1' }, @{ v = '1.0.0-rc.1'; f = 'Pep440'; out = '1.0.0rc1' }
        @{ v = '1.2.3-alpha.4'; f = 'Pep440'; out = '1.2.3a4' }, @{ v = '1.2.3-beta.5'; f = 'Pep440'; out = '1.2.3b5' }
        @{ v = '1.0.0'; f = 'Pep440'; out = '1.0.0' }, @{ v = '1.0.0-rc.1'; f = 'Module'; out = '1.0.0' }
        @{ v = '1.0.0-rc.1'; f = 'Label'; out = 'rc1' }, @{ v = '1.0.0'; f = 'Label'; out = '' }
        @{ v = '1.0.0-rc.1'; f = 'Msix'; out = '1.0.0.0' }
    ) {
        ConvertTo-GuildaVersionFormat -Version $v -Format $f | Should -BeExactly $out
    }
    It 'every component in the repository carries the VERSION file''s version' {
        Test-GuildaVersionConsistency -Root $RepoRoot | Should -BeNullOrEmpty
    }
    It 'sets a new version everywhere, and a final version clears the PowerShell label' {
        $root = New-VersionRoot
        Set-GuildaVersion -Version 2.1.0-beta.3 -Root $root
        Get-GuildaReleaseVersion -Root $root | Should -Be '2.1.0-beta.3'
        Test-GuildaVersionConsistency -Root $root | Should -BeNullOrEmpty
        Get-Content -Raw (Join-Path $root 'src/guilda-cli/pyproject.toml') | Should -Match 'guilda-core==2\.1\.0b3'
        (Import-PowerShellDataFile (Join-Path $root 'src/guilda-pwsh/GuildaAI/GuildaAI.psd1')).PrivateData.PSData.Prerelease | Should -Be 'beta3'
        (Get-Content -Raw (Join-Path $root 'src/guilda-ui/tauri/app/package-lock.json') | ConvertFrom-Json -AsHashtable).version | Should -Be '2.1.0-beta.3'
        Set-GuildaVersion -Version 2.1.0 -Root $root
        (Import-PowerShellDataFile (Join-Path $root 'src/guilda-pwsh/GuildaAI/GuildaAI.psd1')).PrivateData.PSData.Prerelease | Should -Be ''
        Test-GuildaVersionConsistency -Root $root | Should -BeNullOrEmpty
    }
    It 'writes nothing with -WhatIf' {
        $root = New-VersionRoot
        Set-GuildaVersion -Version 9.9.9 -Root $root -WhatIf
        Get-GuildaReleaseVersion -Root $root | Should -Be (Get-GuildaReleaseVersion -Root $RepoRoot)
        Test-GuildaVersionConsistency -Root $root | Should -BeNullOrEmpty
    }
    It 'stops before writing anything when a file no longer matches its pattern' {
        $root = New-VersionRoot
        $tauri = Join-Path $root 'src/guilda-ui/tauri/Cargo.toml'
        (Get-Content -Raw $tauri) -replace '(?m)^version = ', 'version= ' | Set-Content $tauri
        { Set-GuildaVersion -Version 3.0.0 -Root $root } | Should -Throw '*tauri/Cargo.toml*matched 0 time(s)*'
        Get-GuildaReleaseVersion -Root $root | Should -Be (Get-GuildaReleaseVersion -Root $RepoRoot)
        Get-Content -Raw (Join-Path $root 'src/guilda-core/pyproject.toml') | Should -Not -Match '3\.0\.0'
    }
    It 'refuses a bad version' {
        { Set-GuildaVersion -Version 1.0 -Root (New-VersionRoot) } | Should -Throw '*Not a GuildaOS release version*'
    }
}

Describe 'Get-GuildaChangelogSection' {
    It 'returns the section of the current version' {
        $v = Get-GuildaReleaseVersion -Root $RepoRoot
        $text = Get-GuildaChangelogSection -Version $v -Path (Join-Path $RepoRoot 'CHANGELOG.md')
        $text | Should -BeLike "## `[$v`]*"
        $text | Should -Match '### Added'
        $text | Should -Not -Match '## \[Unreleased\]'
    }
    It 'fails for a version it does not have' {
        { Get-GuildaChangelogSection -Version 9.9.9 -Path (Join-Path $RepoRoot 'CHANGELOG.md') } | Should -Throw '*no section for 9.9.9*'
    }
}

Describe 'New-GuildaReleaseBundle and Test-GuildaBundle' {
    BeforeAll {
        $script:Out = Join-Path $TestDrive 'release'
        $script:Result = New-GuildaReleaseBundle -ComponentPath (New-FakeComponent) -OutputDirectory $Out -Root $RepoRoot -GitCommit ('a' * 40)
        $script:Version = Get-GuildaReleaseVersion -Root $RepoRoot
    }

    It 'writes the zip and SHA256SUMS' {
        $Result.Zip | Should -Exist
        Split-Path -Leaf $Result.Zip | Should -Be "GuildaOS-$Version-win-x64.zip"
        (Get-Content (Join-Path $Out 'SHA256SUMS')) | Should -Be "$($Result.Sha256)  GuildaOS-$Version-win-x64.zip"
        (Get-FileHash $Result.Zip -Algorithm SHA256).Hash.ToLowerInvariant() | Should -Be $Result.Sha256
    }
    It 'records the version, commit, components and every file in manifest.json' {
        $m = Get-Content -Raw (Join-Path $Result.Folder 'manifest.json') | ConvertFrom-Json
        $m.version | Should -Be $Version
        $m.gitCommit | Should -Be ('a' * 40)
        $m.signed | Should -BeFalse
        @($m.components) | Should -Be @('PrivSvc', 'Shell', 'Chat', 'Wheelhouse')
        $paths = @($m.files.path)
        foreach ($p in 'Install-GuildaOS.ps1', 'Guilda.Bundle.psm1', 'CHANGELOG.md', 'LICENSES/GPL-3.0-or-later.txt', 'privsvc/GuildaPrivSvc.exe',
            'layer/provisioning/Invoke-GuildaProvision.ps1', 'layer/builder/New-GuildaIso.ps1', 'layer/tools/common/Guilda.Common.psm1',
            'layer/PSScriptAnalyzerSettings.psd1', 'modules/GuildaAI/GuildaAI.psd1', 'wheelhouse/python-version.txt') {
            $paths | Should -Contain $p
        }
        $paths | Should -Not -Contain 'manifest.json'
        @($paths | Where-Object { $_ -match '\.(pdb|pyc)$|__pycache__' }) | Should -BeNullOrEmpty
        @($m.files.sha256 | Where-Object { $_ -notmatch '^[0-9a-f]{64}$' }) | Should -BeNullOrEmpty
    }
    It 'unpacks into one folder that checks clean' {
        $unpacked = Join-Path $TestDrive 'unpacked'
        Expand-Archive -LiteralPath $Result.Zip -DestinationPath $unpacked
        $folder = Join-Path $unpacked "GuildaOS-$Version-win-x64"
        (Test-GuildaBundle -Path $folder).Ok | Should -BeTrue
    }
    It 'finds a changed, a missing and an extra file' {
        $copy = Join-Path $TestDrive 'tampered'
        Copy-Item -LiteralPath $Result.Folder -Destination $copy -Recurse
        'evil' | Add-Content (Join-Path $copy 'Install-GuildaOS.ps1')
        Remove-Item (Join-Path $copy 'CHANGELOG.md')
        'x' | Set-Content (Join-Path $copy 'chat/evil.dll')
        $check = Test-GuildaBundle -Path $copy
        $check.Ok | Should -BeFalse
        $check.Problems | Should -Contain 'Changed: Install-GuildaOS.ps1'
        $check.Problems | Should -Contain 'Missing: CHANGELOG.md'
        $check.Problems | Should -Contain 'Not in manifest.json: chat/evil.dll'
    }
    It 'refuses a bundle without a manifest, or with a path that climbs out' {
        $none = Join-Path $TestDrive 'nomanifest'
        $null = New-Item -ItemType Directory -Path $none
        (Test-GuildaBundle -Path $none).Problems | Should -Contain 'manifest.json is missing.'
        $bad = Join-Path $TestDrive 'badpath'
        Copy-Item -LiteralPath $Result.Folder -Destination $bad -Recurse
        $m = Get-Content -Raw (Join-Path $bad 'manifest.json') | ConvertFrom-Json -AsHashtable
        $m.files += @{ path = '../outside.txt'; size = 1; sha256 = ('0' * 64) }
        $m | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $bad 'manifest.json')
        (Test-GuildaBundle -Path $bad).Problems | Should -Contain "Bad path in manifest.json: '../outside.txt'"
    }
    It 'refuses components it was not given, and drifted versions' {
        { New-GuildaReleaseBundle -ComponentPath @{ PrivSvc = 'x' } -OutputDirectory (Join-Path $TestDrive 'o2') -Root $RepoRoot } | Should -Throw '*not found*'
        $root = New-VersionRoot
        (Get-Content -Raw (Join-Path $root 'src/guilda-core/pyproject.toml')) -replace '(?m)^version = "[^"]+"', 'version = "0.0.1"' | Set-Content (Join-Path $root 'src/guilda-core/pyproject.toml')
        { New-GuildaReleaseBundle -ComponentPath (New-FakeComponent) -OutputDirectory (Join-Path $TestDrive 'o3') -Root $root } | Should -Throw '*differ from VERSION*guilda-core/pyproject.toml*'
    }
}

Describe 'Signature check of a signed release' {
    BeforeAll {
        $script:Folder = (New-GuildaReleaseBundle -ComponentPath (New-FakeComponent) -OutputDirectory (Join-Path $TestDrive 'signed') -Root $RepoRoot -Signed).Folder
        $script:Components = 'PrivSvc', 'Shell', 'Chat', 'Wheelhouse'
    }
    It 'covers GuildaOS binaries and every script, not third-party DLLs' {
        $files = @(Get-GuildaSignableFile -Path $Folder -Component $Components | ForEach-Object { Split-Path -Leaf $_ })
        $files | Should -Contain 'GuildaPrivSvc.exe'
        $files | Should -Contain 'Guilda.PrivSvc.Core.dll'
        $files | Should -Contain 'GuildaShell.exe'
        $files | Should -Contain 'guilda-chat.exe'
        $files | Should -Contain 'Install-GuildaOS.ps1'
        $files | Should -Contain 'Invoke-GuildaProvision.ps1'
        $files | Should -Not -Contain 'Microsoft.WindowsAppRuntime.dll'
    }
    It 'passes when every file is validly signed by one subject' {
        $sig = { param($File) [pscustomobject]@{ Path = $File; Status = 'Valid'; SignerCertificate = [pscustomobject]@{ Subject = 'CN=GuildaOS' } } }
        $r = Test-GuildaBundleSignature -Path $Folder -Component $Components -GetSignature $sig
        $r.Ok | Should -BeTrue
        $r.Subject | Should -Be 'CN=GuildaOS'
    }
    It 'fails on an unsigned file' {
        $sig = { param($File) if ($File -like '*guilda-chat.exe') { [pscustomobject]@{ Status = 'NotSigned'; SignerCertificate = $null } } else { [pscustomobject]@{ Status = 'Valid'; SignerCertificate = [pscustomobject]@{ Subject = 'CN=GuildaOS' } } } }
        $r = Test-GuildaBundleSignature -Path $Folder -Component $Components -GetSignature $sig
        $r.Ok | Should -BeFalse
        @($r.Problems) -like '*NotSigned*guilda-chat.exe' | Should -Not -BeNullOrEmpty
    }
    It 'fails when two publishers signed' {
        $sig = { param($File) $s = if ($File -like '*.ps1') { 'CN=Someone Else' } else { 'CN=GuildaOS' }; [pscustomobject]@{ Status = 'Valid'; SignerCertificate = [pscustomobject]@{ Subject = $s } } }
        $r = Test-GuildaBundleSignature -Path $Folder -Component $Components -GetSignature $sig
        $r.Ok | Should -BeFalse
        @($r.Problems) -like '*more than one subject*' | Should -Not -BeNullOrEmpty
    }
}

Describe 'Installer decisions' {
    It 'installs the defaults when nothing is asked, in order' {
        Resolve-GuildaInstallComponent | Should -Be @('Layer', 'Runtime', 'PrivSvc', 'Shell', 'Terminal')
    }
    It 'adds what a component needs' {
        Resolve-GuildaInstallComponent -Requested 'Chat' | Should -Be @('Layer', 'Runtime', 'Chat')
        Resolve-GuildaInstallComponent -Requested 'claudecode', 'PrivSvc' | Should -Be @('Layer', 'Runtime', 'PrivSvc', 'ClaudeCode')
    }
    It 'refuses an unknown component' {
        { Resolve-GuildaInstallComponent -Requested 'Explorer' } | Should -Throw "*Unknown component 'Explorer'*"
    }
    It 'adds a folder to PATH once, and removes it whatever its case or trailing slash' {
        $bin = 'C:\Program Files\GuildaOS\bin'
        Get-GuildaPathValue -Current 'C:\a;C:\b' -Folder $bin | Should -Be "C:\a;C:\b;$bin"
        Get-GuildaPathValue -Current "C:\a;$bin" -Folder $bin | Should -Be "C:\a;$bin"
        Get-GuildaPathValue -Current 'C:\a;c:\program files\guildaos\BIN\;;C:\b' -Folder $bin -Remove | Should -Be 'C:\a;C:\b'
        Get-GuildaPathValue -Current '' -Folder $bin | Should -Be $bin
    }
    It 'matches the Python the wheels were built for' {
        $wh = Join-Path $TestDrive 'wh'
        $null = New-Item -ItemType Directory -Path $wh -Force
        '3.14' | Set-Content (Join-Path $wh 'python-version.txt')
        Test-GuildaWheelhousePython -Wheelhouse $wh -PythonVersion '3.14.2' | Should -BeTrue
        Test-GuildaWheelhousePython -Wheelhouse $wh -PythonVersion '3.13.9' | Should -BeFalse
        Test-GuildaWheelhousePython -Wheelhouse $wh -PythonVersion '3.140.1' | Should -BeFalse
        Get-GuildaWheelhousePython -Wheelhouse $wh | Should -Be '3.14'
    }
    It 'the installer script parses and never touches what GuildaOS must not' {
        $path = Join-Path $RepoRoot 'tools/release/Install-GuildaOS.ps1'
        $errors = $null
        $null = [Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$errors)
        $errors | Should -BeNullOrEmpty
        $text = Get-Content -Raw $path
        $text | Should -Not -Match 'Set-MpPreference|Add-MpPreference|bcdedit|Set-ExecutionPolicy|Set-NetFirewall|EnableLUA'
        $text | Should -Match "'--no-index'"
    }
}

Describe 'Upgrade path (downgrade and publisher pinning)' {
    It 'orders pre-releases before their release' {
        $keys = '1.0.0', '1.0.0-rc.2', '0.9.10', '1.0.0-alpha.1', '1.0.0-rc.10', '1.0.1-beta.1' | ForEach-Object { [pscustomobject]@{ V = $_; K = ConvertTo-GuildaVersionKey $_ } }
        ($keys | Sort-Object K).V | Should -Be @('0.9.10', '1.0.0-alpha.1', '1.0.0-rc.2', '1.0.0-rc.10', '1.0.0', '1.0.1-beta.1')
        { ConvertTo-GuildaVersionKey '1.0' } | Should -Throw '*Not a GuildaOS version*'
    }
    It 'allows a first install, an upgrade and a repair' {
        (Test-GuildaUpgradePath -Installed $null -Version '1.0.0-rc.1' -Subject $null).Ok | Should -BeTrue
        $old = [pscustomobject]@{ version = '1.0.0-rc.1'; signed = $false }
        (Test-GuildaUpgradePath -Installed $old -Version '1.0.0' -Subject $null).Ok | Should -BeTrue
        (Test-GuildaUpgradePath -Installed $old -Version '1.0.0-rc.1' -Subject $null).Ok | Should -BeTrue
    }
    It 'refuses a downgrade unless asked' {
        $old = [pscustomobject]@{ version = '1.0.0'; signed = $false }
        $r = Test-GuildaUpgradePath -Installed $old -Version '1.0.0-rc.2' -Subject $null
        $r.Ok | Should -BeFalse
        $r.Problems[0] | Should -BeLike '*older*-AllowDowngrade*'
        (Test-GuildaUpgradePath -Installed $old -Version '1.0.0-rc.2' -Subject $null -AllowDowngrade).Ok | Should -BeTrue
    }
    It 'refuses an unsigned release over a signed one, and a different publisher' {
        $old = [pscustomobject]@{ version = '1.0.0'; signed = $true; publisher = 'CN=GuildaOS' }
        (Test-GuildaUpgradePath -Installed $old -Version '1.0.1' -Subject $null).Problems | Should -BeLike '*not:*refusing*'
        (Test-GuildaUpgradePath -Installed $old -Version '1.0.1' -Subject 'CN=Someone Else').Problems | Should -BeLike "*signed by 'CN=GuildaOS'*"
        (Test-GuildaUpgradePath -Installed $old -Version '1.0.1' -Subject 'CN=GuildaOS').Ok | Should -BeTrue
        # An unsigned install (the RC) may move to the first signed release.
        (Test-GuildaUpgradePath -Installed ([pscustomobject]@{ version = '1.0.0-rc.1'; signed = $false; publisher = $null }) -Version '1.0.0' -Subject 'CN=GuildaOS').Ok | Should -BeTrue
    }
}

BeforeDiscovery {
    # The lock checker needs Python with 'packaging' (pytest brings it); without it those tests are skipped.
    $py = @('python3', 'python') | ForEach-Object { Get-Command $_ -ErrorAction SilentlyContinue } | Select-Object -First 1
    $script:HasPackaging = $false
    if ($py) {
        & $py.Source -c 'import packaging' 2>$null
        $script:HasPackaging = $LASTEXITCODE -eq 0
    }
}

Describe 'Wheelhouse hash lock' {
    BeforeAll {
        $script:Python = @('python3', 'python') | ForEach-Object { Get-Command $_ -ErrorAction SilentlyContinue } | Select-Object -First 1
        $script:Checker = Join-Path $RepoRoot 'tools/release/check_wheelhouse_lock.py'
        function script:New-LockRoot {
            param([string]$Lock, [string]$CoreDeps = '"keyring>=25.7,<26"')
            $r = Join-Path $TestDrive ([guid]::NewGuid())
            foreach ($p in 'guilda-core', 'guilda-cli', 'guilda-mcp') {
                $null = New-Item -ItemType Directory -Path (Join-Path $r "src/$p") -Force
                $deps = if ($p -eq 'guilda-core') { $CoreDeps } else { '"guilda-core==1.0.0rc1"' }
                "[project]`nname = `"$p`"`ndependencies = [$deps]" | Set-Content (Join-Path $r "src/$p/pyproject.toml")
            }
            $null = New-Item -ItemType Directory -Path (Join-Path $r 'tools/release/wheelhouse') -Force
            $Lock | Set-Content (Join-Path $r 'tools/release/wheelhouse/requirements.txt')
            $r
        }
        $script:Good = "# target: cpython 3.14 win_amd64`nkeyring==25.7.0 \`n    --hash=sha256:$('a' * 64)`npywin32-ctypes==0.2.3 \`n    --hash=sha256:$('b' * 64)"
    }
    It 'the committed lock covers every runtime dependency, pinned and hashed' -Skip:(-not $script:HasPackaging) {
        $out = & $Python.Source $Checker 2>&1
        $LASTEXITCODE | Should -Be 0 -Because ($out -join "`n")
        "$out" | Should -BeLike '*target cpython 3.14 win_amd64*'
    }
    It 'passes a consistent lock' -Skip:(-not $script:HasPackaging) {
        & $Python.Source $Checker --root (New-LockRoot -Lock $Good) *> $null
        $LASTEXITCODE | Should -Be 0
    }
    It 'refuses <case>' -Skip:(-not $script:HasPackaging) -ForEach @(
        @{ case = 'a package without a hash'; lock = "# target: cpython 3.14 win_amd64`nkeyring==25.7.0"; deps = '"keyring>=25.7,<26"'; err = '*keyring: no --hash*' }
        @{ case = 'an unpinned package'; lock = "# target: cpython 3.14 win_amd64`nkeyring>=25 --hash=sha256:$('a' * 64)"; deps = '"keyring>=25.7,<26"'; err = '*not pinned*' }
        @{ case = 'a missing dependency'; lock = "# target: cpython 3.14 win_amd64`nkeyring==25.7.0 --hash=sha256:$('a' * 64)"; deps = '"keyring>=25.7,<26", "mcp>=2.3,<3"'; err = '*mcp*not in the lock*' }
        @{ case = 'a pin outside the range'; lock = "# target: cpython 3.14 win_amd64`nkeyring==24.1.0 --hash=sha256:$('a' * 64)"; deps = '"keyring>=25.7,<26"'; err = '*the lock has 24.1.0*' }
        @{ case = 'no target line'; lock = "keyring==25.7.0 --hash=sha256:$('a' * 64)"; deps = '"keyring>=25.7,<26"'; err = '*target*' }
    ) {
        $out = & $Python.Source $Checker --root (New-LockRoot -Lock $lock -CoreDeps $deps) 2>&1
        $LASTEXITCODE | Should -Be 1
        ($out -join "`n") | Should -BeLike $err
    }
    It 'the release build installs dependencies only from the lock, with hashes and binary wheels' {
        $text = Get-Content -Raw (Join-Path $RepoRoot 'tools/release/Build-GuildaRelease.ps1')
        $text | Should -Match "'--require-hashes', '--only-binary', ':all:', '--no-deps', '-r', \`$lock"
        $text | Should -Match "'--no-deps', 'src/guilda-core', 'src/guilda-cli', 'src/guilda-mcp'"
    }
}

Describe 'GitHub Actions pinning' {
    It 'pins every action in <_> to a full commit SHA with its version' -ForEach @('ci.yml', 'release.yml') {
        $lines = Get-Content (Join-Path $RepoRoot ".github/workflows/$_") | Where-Object { $_ -match '^\s*(-\s+)?uses:' }
        $lines.Count | Should -BeGreaterThan 0
        foreach ($l in $lines) { $l | Should -Match 'uses: [\w.-]+/[\w.-]+@[0-9a-f]{40} # v\d+\.\d+\.\d+$' }
    }
}

Describe 'NuGet lock files' {
    BeforeDiscovery {
        $root = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
        $script:Projects = Get-ChildItem (Join-Path $root 'src') -Recurse -Filter '*.csproj' |
            Where-Object FullName -NotMatch '[\\/](bin|obj)[\\/]' | ForEach-Object FullName
        $script:Props = @('src/guilda-privsvc', 'src/guilda-ui/winui')
    }
    It 'restores <_> with a lock file and refuses drift in CI' -ForEach $Props {
        [xml]$x = Get-Content -Raw (Join-Path $RepoRoot "$_/Directory.Build.props")
        $pg = @($x.Project.PropertyGroup)
        ($pg.RestorePackagesWithLockFile | Where-Object { $_ }) | Should -Be 'true'
        $locked = $pg | ForEach-Object { $_.SelectNodes('RestoreLockedMode') } | Select-Object -First 1
        $locked.InnerText | Should -Be 'true'
        $locked.Condition | Should -Match "'\`$\(CI\)' == 'true'"
        ($pg.RuntimeIdentifiers | Where-Object { $_ }) | Should -Match '(^|;)win-x64(;|$)'
    }
    It 'commits a lock for <_> that covers win-x64' -ForEach $Projects {
        $lock = Join-Path (Split-Path $_) 'packages.lock.json'
        Test-Path -LiteralPath $lock | Should -BeTrue -Because "restore writes it; commit $lock"
        $deps = (Get-Content -Raw $lock | ConvertFrom-Json -AsHashtable).dependencies
        @($deps.Keys | Where-Object { $_ -like '*/win-x64' }).Count | Should -Be 1
        @($deps.Keys | Where-Object { $_ -match '/(linux|osx)-' }).Count | Should -Be 0 -Because 'a host runtime in the lock breaks the locked restore on Windows'
    }
}
