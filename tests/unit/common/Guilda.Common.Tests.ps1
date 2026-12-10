# SPDX-License-Identifier: Apache-2.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.6.0' }

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
    Import-Module (Join-Path $RepoRoot 'tools/common/Guilda.Common.psm1') -Force
    $env:GUILDA_LOG_DIR = Join-Path ([IO.Path]::GetTempPath()) "guilda-test-logs-$([guid]::NewGuid())"
}

AfterAll {
    if (Test-Path $env:GUILDA_LOG_DIR) { Remove-Item $env:GUILDA_LOG_DIR -Recurse -Force }
    Remove-Item Env:GUILDA_LOG_DIR -ErrorAction SilentlyContinue
}

Describe 'Test-GuildaSha256Format' {
    It 'accepts a 64-char hex digest (<case>)' -ForEach @(
        @{ case = 'lower'; value = ('a' * 64) }
        @{ case = 'upper'; value = ('F0' * 32) }
    ) {
        Test-GuildaSha256Format -Value $value | Should -BeTrue
    }
    It 'rejects <case>' -ForEach @(
        @{ case = 'empty'; value = '' }
        @{ case = 'too short'; value = ('a' * 63) }
        @{ case = 'non-hex'; value = ('g' * 64) }
        @{ case = 'with spaces'; value = (' ' + 'a' * 64) }
    ) {
        Test-GuildaSha256Format -Value $value | Should -BeFalse
    }
}

Describe 'Write-GuildaLog' {
    It 'writes a JSON line with level, component and data' {
        Write-GuildaLog -Message 'hello' -Component 'unit-test' -Data @{ k = 'v' } 6>$null
        $file = Join-Path $env:GUILDA_LOG_DIR 'unit-test.log'
        $file | Should -Exist
        $entry = Get-Content $file -Tail 1 | ConvertFrom-Json
        $entry.message | Should -Be 'hello'
        $entry.level | Should -Be 'Info'
        $entry.component | Should -Be 'unit-test'
        $entry.data.k | Should -Be 'v'
    }
    It 'rejects component names that could escape the log directory' {
        { Write-GuildaLog -Message 'x' -Component '../evil' } | Should -Throw
    }
    It 'respects GUILDA_LOG_LEVEL' {
        $env:GUILDA_LOG_LEVEL = 'Warning'
        try {
            Write-GuildaLog -Message 'quiet' -Component 'level-test' 6>$null
            Join-Path $env:GUILDA_LOG_DIR 'level-test.log' | Should -Not -Exist
        } finally { Remove-Item Env:GUILDA_LOG_LEVEL }
    }
}

Describe 'Get-GuildaIsoManifest' {
    It 'loads the repository manifest' {
        $m = Get-GuildaIsoManifest -Path (Join-Path $RepoRoot 'builder/manifests/iso-hashes.json')
        $m.schemaVersion | Should -Be 1
    }
    It 'rejects entries with missing fields' {
        $p = Join-Path $TestDrive 'bad.json'
        '{"schemaVersion":1,"isos":[{"name":"x","sha256":"' + ('a' * 64) + '"}]}' | Set-Content $p
        { Get-GuildaIsoManifest -Path $p } | Should -Throw '*missing*'
    }
    It 'rejects invalid hashes' {
        $p = Join-Path $TestDrive 'badhash.json'
        @{ schemaVersion = 1; isos = @(@{ name = 'x'; edition = 'Pro'; version = '26H2'; language = 'es-ES'; arch = 'x64'; sha256 = 'nothex'; source = 'https://example.invalid' }) } |
            ConvertTo-Json -Depth 4 | Set-Content $p
        { Get-GuildaIsoManifest -Path $p } | Should -Throw '*invalid sha256*'
    }
    It 'rejects unknown schema versions' {
        $p = Join-Path $TestDrive 'v2.json'
        '{"schemaVersion":2,"isos":[]}' | Set-Content $p
        { Get-GuildaIsoManifest -Path $p } | Should -Throw '*schemaVersion*'
    }
}

Describe 'Assert-GuildaIsoHash' {
    BeforeAll {
        $script:Iso = Join-Path $TestDrive 'fake.iso'
        [IO.File]::WriteAllText($Iso, 'not really an iso')
        $script:IsoHash = (Get-FileHash $Iso -Algorithm SHA256).Hash.ToLowerInvariant()
    }

    It 'passes with the right expected hash (case-insensitive)' {
        $r = Assert-GuildaIsoHash -Path $Iso -ExpectedSha256 $IsoHash.ToUpperInvariant() 6>$null
        $r.Verified | Should -BeTrue
        $r.Sha256 | Should -Be $IsoHash
    }
    It 'throws on mismatch' {
        { Assert-GuildaIsoHash -Path $Iso -ExpectedSha256 ('0' * 64) 6>$null } | Should -Throw '*mismatch*'
    }
    It 'throws on a malformed expected hash' {
        { Assert-GuildaIsoHash -Path $Iso -ExpectedSha256 'abc' } | Should -Throw '*not a valid*'
    }
    It 'throws when the ISO does not exist' {
        { Assert-GuildaIsoHash -Path (Join-Path $TestDrive 'missing.iso') -ExpectedSha256 $IsoHash } | Should -Throw '*not found*'
    }
    It 'requires an expected hash, a manifest or an explicit skip' {
        { Assert-GuildaIsoHash -Path $Iso } | Should -Throw '*ExpectedSha256*'
    }
    It 'accepts a hash listed in the manifest' {
        $p = Join-Path $TestDrive 'ok.json'
        @{ schemaVersion = 1; isos = @(@{ name = 'Win11 test'; edition = 'EnterpriseEval'; version = '26H2'; language = 'en-US'; arch = 'x64'; sha256 = $IsoHash; source = 'https://example.invalid' }) } |
            ConvertTo-Json -Depth 4 | Set-Content $p
        $r = Assert-GuildaIsoHash -Path $Iso -ManifestPath $p 6>$null
        $r.Verified | Should -BeTrue
        $r.ManifestEntry.name | Should -Be 'Win11 test'
    }
    It 'rejects a hash not listed in the manifest' {
        { Assert-GuildaIsoHash -Path $Iso -ManifestPath (Join-Path $RepoRoot 'builder/manifests/iso-hashes.json') 6>$null } |
            Should -Throw '*not listed*'
    }
    It 'skips with a warning when asked' {
        $r = Assert-GuildaIsoHash -Path $Iso -SkipHashCheck 3>$null
        $r.Verified | Should -BeFalse
    }
}
