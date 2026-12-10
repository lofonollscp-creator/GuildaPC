# SPDX-License-Identifier: GPL-3.0-or-later
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.6.0' }

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
    $script:ClaudeDir = Join-Path $RepoRoot 'provisioning/claude'
    Import-Module (Join-Path $ClaudeDir 'Guilda.ClaudeCode.psm1') -Force

    function Write-TestSkill([string]$Root, [string]$Name, [string]$Text) {
        $dir = Join-Path $Root $Name
        $null = New-Item -ItemType Directory -Path $dir -Force
        Set-Content -LiteralPath (Join-Path $dir 'SKILL.md') -Value $Text -NoNewline
    }
}

Describe 'The shipped CLAUDE.md and skills' {
    It 'marks the CLAUDE.md as the GuildaOS one' {
        Test-GuildaClaudeMd -Text (Get-Content -Raw -LiteralPath (Join-Path $ClaudeDir 'CLAUDE.md')) | Should -BeTrue
    }

    It 'names the MCP tools by the server name it registers' {
        $text = Get-Content -Raw -LiteralPath (Join-Path $ClaudeDir 'CLAUDE.md')
        $text | Should -Match ([regex]::Escape("mcp__$(Get-GuildaMcpServerName)__"))
    }

    It 'ships five valid skills' {
        $skills = Get-GuildaSkill -Path (Join-Path $ClaudeDir 'skills')
        $skills.Name | Should -Be @('guilda-packages', 'guilda-policies', 'guilda-rebuild-iso', 'guilda-services', 'guilda-undo')
        $skills | ForEach-Object { $_.Description | Should -Match 'Use when' }
    }

    It 'only refers to guilda tools that guilda-mcp offers' {
        $known = 'fs_read', 'fs_list', 'fs_search', 'fs_write', 'system_info', 'system_changes', 'system_service', 'system_policy', 'system_package'
        $files = @(Join-Path $ClaudeDir 'CLAUDE.md') + @(Get-ChildItem (Join-Path $ClaudeDir 'skills') -Recurse -Filter SKILL.md).FullName
        foreach ($file in $files) {
            foreach ($m in [regex]::Matches((Get-Content -Raw -LiteralPath $file), 'mcp__guilda__([a-z_]+)')) {
                $m.Groups[1].Value | Should -BeIn $known -Because $file
            }
        }
    }
}

Describe 'Skill validation' {
    BeforeEach { $script:Root = Join-Path $TestDrive ([guid]::NewGuid()) }

    It 'reads name and description' {
        Write-TestSkill $Root 'guilda-demo' "---`nname: guilda-demo`ndescription: Demo. Use when testing.`n---`nBody"
        $skill = Get-GuildaSkill -Path $Root
        $skill.Name | Should -Be 'guilda-demo'
        $skill.Description | Should -Be 'Demo. Use when testing.'
    }

    It 'refuses <Case>' -ForEach @(
        @{ Case = 'front matter not on the first line'; Folder = 'guilda-demo'; Text = "`n---`nname: guilda-demo`ndescription: d`n---`n"; Error = '*must start*' }
        @{ Case = 'unclosed front matter'; Folder = 'guilda-demo'; Text = "---`nname: guilda-demo`ndescription: d`nbody"; Error = '*not closed*' }
        @{ Case = 'a name that differs from the folder'; Folder = 'guilda-demo'; Text = "---`nname: other`ndescription: d`n---`n"; Error = "*must be 'guilda-demo'*" }
        @{ Case = 'a missing description'; Folder = 'guilda-demo'; Text = "---`nname: guilda-demo`n---`n"; Error = '*description*' }
        @{ Case = 'a description YAML would misread'; Folder = 'guilda-demo'; Text = "---`nname: guilda-demo`ndescription: Note: this`n---`n"; Error = '*plain text*' }
        @{ Case = 'a folder outside the guilda- namespace'; Folder = 'Demo'; Text = "---`nname: Demo`ndescription: d`n---`n"; Error = '*must match*' }
    ) {
        Write-TestSkill $Root $Folder $Text
        { Get-GuildaSkill -Path $Root } | Should -Throw $Error
    }

    It 'refuses a folder without SKILL.md' {
        $null = New-Item -ItemType Directory -Path (Join-Path $Root 'guilda-empty') -Force
        { Get-GuildaSkill -Path $Root } | Should -Throw '*SKILL.md is missing*'
    }
}

Describe 'Claude Code paths and registration' {
    It 'uses the managed folder under Program Files' {
        Get-GuildaClaudeManagedRoot -ProgramFiles 'C:\Program Files' | Should -Be ([IO.Path]::Join('C:\Program Files', 'ClaudeCode'))
    }

    It 'recognises only its own CLAUDE.md' {
        Test-GuildaClaudeMd -Text "# Company policy`nDo X." | Should -BeFalse
        Test-GuildaClaudeMd -Text '' | Should -BeFalse
        Test-GuildaClaudeMd -Text ("1`n2`n3`n4`n5`n" + (Get-GuildaClaudeMdMarker)) | Should -BeFalse
    }

    It 'registers a user-scope stdio server named guilda, with the command after --' {
        $command = if ($IsWindows) { 'C:\venv\Scripts\guilda-mcp.exe' } else { '/opt/venv/bin/guilda-mcp' }
        $arguments = Get-GuildaMcpAddArgument -Command $command
        $arguments | Should -Be @('mcp', 'add', '--transport', 'stdio', '--scope', 'user', 'guilda', '--', $command)
    }

    It 'refuses a relative command' {
        { Get-GuildaMcpAddArgument -Command 'guilda-mcp' } | Should -Throw '*absolute*'
    }

    It 'finds guilda-mcp next to the core Python first' {
        $bin = Join-Path $TestDrive 'venv-bin'
        $null = New-Item -ItemType Directory -Path $bin -Force
        $exe = Join-Path $bin ($IsWindows ? 'guilda-mcp.exe' : 'guilda-mcp')
        Set-Content -LiteralPath $exe -Value ''
        Resolve-GuildaMcpCommand -CorePython (Join-Path $bin 'pythonw.exe') -Find { throw 'PATH must not be searched' } | Should -Be $exe
    }

    It 'falls back to PATH, and returns nothing when it is missing' {
        $onPath = if ($IsWindows) { 'C:\tools\guilda-mcp.exe' } else { '/usr/local/bin/guilda-mcp' }
        Resolve-GuildaMcpCommand -CorePython '' -Find { $onPath } | Should -Be $onPath
        Resolve-GuildaMcpCommand -CorePython '' -Find { $null } | Should -BeNullOrEmpty
        Resolve-GuildaMcpCommand -CorePython '' -Find { 'guilda-mcp' } | Should -BeNullOrEmpty
    }
}

Describe 'Install-GuildaClaudeCode.ps1' {
    It 'refuses to run outside Windows' -Skip:$IsWindows {
        { & (Join-Path $ClaudeDir 'Install-GuildaClaudeCode.ps1') -Scope User -WhatIf } | Should -Throw '*Windows*'
    }
}
