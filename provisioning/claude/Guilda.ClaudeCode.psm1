# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
    Pure helpers for setting up Claude Code on a GuildaOS PC (W7, ADR-0016).
.DESCRIPTION
    Nothing here changes the system. Install-GuildaClaudeCode.ps1 applies what these functions return, so
    the paths, the skill files and the registration command are unit-tested on any OS.

    System part (elevated): the GuildaOS CLAUDE.md and skills go to Claude Code's managed folder,
    C:\Program Files\ClaudeCode, which only administrators can write. Claude Code loads them for every user.
    User part: guilda-mcp is registered as the user's stdio MCP server "guilda" (claude mcp add --scope user).
#>
#Requires -Version 7.4
Set-StrictMode -Version Latest

$script:ServerName = 'guilda'
# The first lines of our CLAUDE.md carry this; anything else in the managed folder is left alone.
$script:Marker = 'GuildaOS system CLAUDE.md'
$script:SkillNamePattern = '^guilda-[a-z0-9]+(-[a-z0-9]+)*$'

function Get-GuildaMcpServerName { $script:ServerName }

function Get-GuildaClaudeMdMarker { $script:Marker }

function Get-GuildaClaudeManagedRoot {
    <# .SYNOPSIS Claude Code's managed (system-wide) folder on Windows. #>
    [OutputType([string])]
    param([string]$ProgramFiles = $env:ProgramFiles)
    if (-not $ProgramFiles) { throw 'ProgramFiles is not set: this is a Windows path.' }
    [IO.Path]::Join($ProgramFiles, 'ClaudeCode')
}

function Test-GuildaClaudeMd {
    <# .SYNOPSIS True when a CLAUDE.md text is the one GuildaOS installs (its marker is in the first lines). #>
    [OutputType([bool])]
    param([AllowEmptyString()][string]$Text)
    $head = ($Text -split "`r?`n" | Select-Object -First 5) -join "`n"
    $head.Contains($script:Marker)
}

function Get-GuildaSkill {
    <#
    .SYNOPSIS
        The skills under a folder: one subfolder per skill, each with a SKILL.md whose YAML front matter
        starts on the first line and gives a name equal to the folder name and a description.
    .OUTPUTS
        Objects with Name, Description and Path (the skill folder). Throws on the first bad skill.
    #>
    [OutputType([pscustomobject[]])]
    param([Parameter(Mandatory)][string]$Path)
    $skills = foreach ($dir in Get-ChildItem -LiteralPath $Path -Directory | Sort-Object Name) {
        if ($dir.Name -notmatch $script:SkillNamePattern) { throw "Skill folder '$($dir.Name)' must match $script:SkillNamePattern." }
        $file = Join-Path $dir.FullName 'SKILL.md'
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { throw "$($dir.Name): SKILL.md is missing." }
        $lines = @(Get-Content -LiteralPath $file)
        if ($lines.Count -lt 3 -or $lines[0] -ne '---') { throw "$($dir.Name): SKILL.md must start with '---' front matter." }
        $end = [array]::IndexOf($lines, '---', 1)
        if ($end -lt 0) { throw "$($dir.Name): the front matter is not closed with '---'." }
        $fields = @{}
        foreach ($line in $lines[1..($end - 1)]) {
            if ($line -match '^([a-z][a-z-]*):\s*(.+)$') { $fields[$Matches[1]] = $Matches[2].Trim() }
        }
        if ($fields['name'] -ne $dir.Name) { throw "$($dir.Name): front matter name must be '$($dir.Name)'." }
        if (-not $fields['description'] -or $fields['description'].Length -gt 1024) {
            throw "$($dir.Name): a description of at most 1024 characters is required."
        }
        # Plain YAML scalars: a ': ' or ' #' would change their meaning, and quotes are not parsed here.
        if ($fields['description'] -match ': | #|^[''"&*!|>%@`]') { throw "$($dir.Name): write the description as plain text without ': ', ' #' or a leading quote." }
        if ($lines.Count -gt 500) { throw "$($dir.Name): keep SKILL.md under 500 lines." }
        [pscustomobject]@{ Name = $dir.Name; Description = $fields['description']; Path = $dir.FullName }
    }
    , @($skills)
}

function Get-GuildaMcpAddArgument {
    <#
    .SYNOPSIS
        The arguments of "claude mcp add" that register guilda-mcp for the current user over stdio.
    .PARAMETER Command
        Absolute path of guilda-mcp.exe (the console script of the Python environment it is installed in).
    #>
    [OutputType([string[]])]
    param([Parameter(Mandatory)][string]$Command)
    if (-not [IO.Path]::IsPathFullyQualified($Command)) { throw "Give guilda-mcp as an absolute path: $Command" }
    , @('mcp', 'add', '--transport', 'stdio', '--scope', 'user', $script:ServerName, '--', $Command)
}

function Resolve-GuildaMcpCommand {
    <#
    .SYNOPSIS
        Where guilda-mcp is: next to the Python the shell uses (GUILDA_CORE_PYTHON), else on PATH.
    .OUTPUTS
        The absolute path, or $null when it cannot be found.
    #>
    [OutputType([string])]
    param(
        [AllowEmptyString()][string]$CorePython = $env:GUILDA_CORE_PYTHON,
        [scriptblock]$Find = { param($n) Get-Command $n -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty Source }
    )
    $names = if ($IsWindows) { @('guilda-mcp.exe') } else { @('guilda-mcp') }
    if ($CorePython) {
        foreach ($name in $names) {
            $candidate = Join-Path (Split-Path -Parent $CorePython) $name
            if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
        }
    }
    foreach ($name in $names) {
        $found = & $Find $name
        if ($found -and [IO.Path]::IsPathFullyQualified($found)) { return $found }
    }
    $null
}

Export-ModuleMember -Function Get-GuildaMcpServerName, Get-GuildaClaudeMdMarker, Get-GuildaClaudeManagedRoot,
    Test-GuildaClaudeMd, Get-GuildaSkill, Get-GuildaMcpAddArgument, Resolve-GuildaMcpCommand
