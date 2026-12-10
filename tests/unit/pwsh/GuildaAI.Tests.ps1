# SPDX-License-Identifier: GPL-3.0-or-later
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.6.0' }

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
    Import-Module (Join-Path $RepoRoot 'src/guilda-pwsh/GuildaAI/GuildaAI.psd1') -Force
}

AfterAll {
    Remove-Module GuildaAI -ErrorAction SilentlyContinue
}

Describe 'GuildaAI module' {
    It 'exports only the documented functions' {
        (Get-Module GuildaAI).ExportedFunctions.Keys | Sort-Object | Should -Be @(
            'Enable-GuildaKeyHandler', 'Get-GuildaCommandSuggestion', 'Get-GuildaErrorExplanation',
            'Get-GuildaTerminalFragment', 'Install-GuildaTerminalProfile', 'Uninstall-GuildaTerminalProfile')
    }

    It 'has a valid manifest' {
        $manifest = Test-ModuleManifest (Join-Path $RepoRoot 'src/guilda-pwsh/GuildaAI/GuildaAI.psd1')
        $version = (Get-Content -Raw (Join-Path $PSScriptRoot '../../../VERSION')).Trim()
        $manifest.Version.ToString() | Should -Be $version.Split('-')[0]
        # A pre-release label goes in PSData.Prerelease, without its dot (rc.1 -> rc1).
        $label = if ($version.Contains('-')) { $version.Split('-')[1].Replace('.', '') } else { $null }
        $manifest.PrivateData.PSData['Prerelease'] | Should -Be $label
    }
}

Describe 'Command suggestions' {
    It 'asks guilda suggest with the folder and the request after --' {
        Mock -ModuleName GuildaAI Invoke-GuildaCli { [pscustomobject]@{ ExitCode = 0; Output = 'Get-ChildItem *.log' } }
        Get-GuildaCommandSuggestion -Request 'list logs' -WorkingDirectory 'C:\work' | Should -Be 'Get-ChildItem *.log'
        Should -Invoke -ModuleName GuildaAI Invoke-GuildaCli -Times 1 -Exactly -ParameterFilter {
            ($ArgumentList -join '|') -eq 'suggest|--cwd|C:\work|--|list logs'
        }
    }

    It 'passes on the reason when there is no command' -ForEach @(
        @{ Code = 3; Output = '# would format a disk'; Expected = '# would format a disk' }
        @{ Code = 3; Output = ''; Expected = '# The assistant gave no command for that.' }
        @{ Code = 2; Output = 'guilda: no key'; Expected = '# guilda failed: guilda: no key' }
    ) {
        Mock -ModuleName GuildaAI Invoke-GuildaCli { [pscustomobject]@{ ExitCode = $Code; Output = $Output } }
        Get-GuildaCommandSuggestion -Request 'x' | Should -Be $Expected
    }

    It 'fails clearly when the CLI is missing' {
        InModuleScope GuildaAI {
            $saved = $script:GuildaCommand
            try {
                $script:GuildaCommand = 'guilda-command-that-does-not-exist'
                { Invoke-GuildaCli -ArgumentList @('suggest') } | Should -Throw '*was not found on PATH*'
            } finally {
                $script:GuildaCommand = $saved
            }
        }
    }

    It 'runs a real command and collects its exit code and output' {
        InModuleScope GuildaAI {
            $saved = $script:GuildaCommand
            try {
                $script:GuildaCommand = 'pwsh'
                $r = Invoke-GuildaCli -ArgumentList @('-NoProfile', '-Command', 'Write-Output hello; exit 3')
                $r.ExitCode | Should -Be 3
                $r.Output | Should -Be 'hello'
                $r = Invoke-GuildaCli -ArgumentList @('-NoProfile', '-Command', '"got " + [Console]::In.ReadToEnd().Trim()') -InputText 'line'
                $r.Output | Should -Be 'got line'
            } finally {
                $script:GuildaCommand = $saved
            }
        }
    }
}

Describe 'Explaining errors' {
    It 'sends the command line, message and id of the error on stdin' {
        Mock -ModuleName GuildaAI Invoke-GuildaCli { [pscustomobject]@{ ExitCode = 0; Output = 'The path does not exist.' } }
        try { Get-Item -LiteralPath 'TestDrive:/missing.txt' -ErrorAction Stop } catch { $record = $_ }
        Get-GuildaErrorExplanation -ErrorRecord $record | Should -Be 'The path does not exist.'
        Should -Invoke -ModuleName GuildaAI Invoke-GuildaCli -Times 1 -Exactly -ParameterFilter {
            ($ArgumentList -join '|') -eq 'suggest|--explain' -and
            $InputText -like 'Command: *Get-Item*' -and $InputText -like '*Error: *missing.txt*' -and
            $InputText -like '*id: PathNotFound*'
        }
    }

    It 'reports a CLI failure' {
        Mock -ModuleName GuildaAI Invoke-GuildaCli { [pscustomobject]@{ ExitCode = 2; Output = 'guilda: no key' } }
        $record = [System.Management.Automation.ErrorRecord]::new([Exception]::new('boom'), 'Id', 'NotSpecified', $null)
        Get-GuildaErrorExplanation -ErrorRecord $record | Should -Be 'guilda failed: guilda: no key'
    }

    It 'says so when there is no error' {
        Mock -ModuleName GuildaAI Get-Variable { @() } -ParameterFilter { $Name -eq 'Error' }
        Mock -ModuleName GuildaAI Invoke-GuildaCli { throw 'must not be called' }
        Get-GuildaErrorExplanation | Should -Be 'There is no error to explain.'
    }
}

Describe 'Ctrl+G' {
    BeforeEach {
        $script:replaced = [System.Collections.Generic.List[string]]::new()
        $script:printed = [System.Collections.Generic.List[string]]::new()
        $script:replace = { param($t) $script:replaced.Add($t) }
        $script:print = { param($t) $script:printed.Add($t) }
    }

    It 'replaces the line with the suggested command, without running it' {
        InModuleScope GuildaAI -Parameters @{ R = $script:replace; P = $script:print } {
            Mock Get-GuildaCommandSuggestion { 'Get-Service spooler' }
            Invoke-GuildaKeyHandler -Line 'is the printer service running' -Replace $R -Print $P | Should -Be 'replaced'
        }
        $script:replaced | Should -Be @('Get-Service spooler')
        $script:printed.Count | Should -Be 0
    }

    It 'shows the reason and keeps the line when there is no command' {
        InModuleScope GuildaAI -Parameters @{ R = $script:replace; P = $script:print } {
            Mock Get-GuildaCommandSuggestion { '# not something to do from a script' }
            Invoke-GuildaKeyHandler -Line 'x' -Replace $R -Print $P | Should -Be 'none'
        }
        $script:replaced.Count | Should -Be 0
        $script:printed | Should -Be @('# not something to do from a script')
    }

    It 'explains the last error on an empty line' {
        InModuleScope GuildaAI -Parameters @{ R = $script:replace; P = $script:print } {
            Mock Get-GuildaErrorExplanation { 'explanation' }
            Invoke-GuildaKeyHandler -Line '  ' -Replace $R -Print $P | Should -Be 'explained'
        }
        $script:printed | Should -Be @('explanation')
    }

    It 'binds Ctrl+g through PSReadLine, and -WhatIf binds nothing' {
        Mock -ModuleName GuildaAI Get-Command { $true } -ParameterFilter { $Name -eq 'Set-PSReadLineKeyHandler' }
        $bound = [System.Collections.Generic.List[string]]::new()
        Set-Item -Path function:global:Set-PSReadLineKeyHandler -Value { $bound.Add(($args | Select-Object -First 2) -join ' ') }.GetNewClosure()
        try {
            Enable-GuildaKeyHandler -WhatIf
            $bound.Count | Should -Be 0
            Enable-GuildaKeyHandler
            $bound.Count | Should -Be 1
            $bound[0] | Should -Match 'Ctrl\+g'
        } finally {
            Remove-Item -Path function:global:Set-PSReadLineKeyHandler
        }
    }

    It 'refuses without PSReadLine' {
        Mock -ModuleName GuildaAI Get-Command { $null } -ParameterFilter { $Name -eq 'Set-PSReadLineKeyHandler' }
        { Enable-GuildaKeyHandler } | Should -Throw '*PSReadLine*'
    }
}

Describe 'Windows Terminal profile' {
    It 'computes fragment GUIDs as Windows Terminal does' {
        InModuleScope GuildaAI {
            # The example in Microsoft's JSON fragment documentation: app "Git", profile "Git Bash".
            $app = Get-GuildaUuidV5 -Namespace $script:FragmentNamespace -Name 'Git'
            Get-GuildaUuidV5 -Namespace $app -Name 'Git Bash' | Should -Be ([guid]'2ece5bfe-50ed-5f3a-ab87-5cd4baafed2b')
        }
    }

    It 'describes one GuildaOS profile that loads the module' {
        $fragment = Get-GuildaTerminalFragment -IconPath 'C:\x\guilda.ico'
        $fragment.profiles.Count | Should -Be 1
        $p = $fragment.profiles[0]
        $p.guid | Should -Be '{f52d8cf0-f835-510d-a4b4-36f31a40267d}'
        $p.name | Should -Be 'GuildaOS'
        $p.commandline | Should -BeLike '*Import-Module GuildaAI; Enable-GuildaKeyHandler*'
        $p.icon | Should -Be 'C:\x\guilda.ico'
        (Get-GuildaTerminalFragment).profiles[0].Contains('icon') | Should -BeFalse
    }

    It 'writes UTF-8 JSON without a BOM, copies the icon, and removes it again' {
        $root = Join-Path $TestDrive 'Fragments'
        $icon = Join-Path $TestDrive 'guilda.ico'
        Set-Content -LiteralPath $icon -Value 'icon' -NoNewline
        Install-GuildaTerminalProfile -Root $root -IconPath $icon -WhatIf | Should -BeNullOrEmpty
        Test-Path $root | Should -BeFalse
        $path = Install-GuildaTerminalProfile -Root $root -IconPath $icon
        $path | Should -Be (Join-Path (Join-Path $root 'GuildaOS') 'guildaos.json')
        $bytes = [System.IO.File]::ReadAllBytes($path)
        $bytes[0] | Should -Be ([byte][char]'{')
        $json = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        $json.profiles[0].name | Should -Be 'GuildaOS'
        $json.profiles[0].icon | Should -Be (Join-Path (Join-Path $root 'GuildaOS') 'guilda.ico')
        Test-Path (Join-Path $root 'GuildaOS/guilda.ico') | Should -BeTrue
        Uninstall-GuildaTerminalProfile -Root $root -WhatIf
        Test-Path (Join-Path $root 'GuildaOS') | Should -BeTrue
        Uninstall-GuildaTerminalProfile -Root $root
        Test-Path (Join-Path $root 'GuildaOS') | Should -BeFalse
        Uninstall-GuildaTerminalProfile -Root $root  # nothing left: no error
    }
}
