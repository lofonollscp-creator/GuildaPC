# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
    Sets up Claude Code on a GuildaOS PC: the system CLAUDE.md and skills, and the guilda MCP server (W7, ADR-0016).
.DESCRIPTION
    Two parts, run separately because they need different rights:

    -Scope System (elevated PowerShell): copies provisioning/claude/CLAUDE.md and skills/guilda-* to Claude
    Code's managed folder, C:\Program Files\ClaudeCode (CLAUDE.md and .claude\skills\<name>). Claude Code
    loads them for every user, and only administrators can change them. A CLAUDE.md there that GuildaOS did
    not install is never overwritten, and other managed files (settings, MCP policy) are not touched.

    -Scope User (as yourself, not elevated): registers guilda-mcp as your stdio MCP server "guilda" with
    "claude mcp add --scope user". Claude Code must be installed (dev profile, winget Anthropic.ClaudeCode)
    and guilda-mcp too (pip install -e src/guilda-mcp in the same environment as guilda-core).

    No API key, account or login is set up: you sign in to Claude Code yourself the first time you run it.
    -Uninstall removes what the chosen scope installed, and nothing else.
.EXAMPLE
    .\provisioning\claude\Install-GuildaClaudeCode.ps1 -Scope System -WhatIf
.EXAMPLE
    .\provisioning\claude\Install-GuildaClaudeCode.ps1 -Scope User
.EXAMPLE
    .\provisioning\claude\Install-GuildaClaudeCode.ps1 -Scope User -Uninstall
#>
#Requires -Version 7.4
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][ValidateSet('System', 'User')][string]$Scope,
    # guilda-mcp.exe; default: next to GUILDA_CORE_PYTHON, else on PATH.
    [string]$McpCommand = '',
    [switch]$Uninstall
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Guilda.ClaudeCode.psm1') -Force
Import-Module (Join-Path $PSScriptRoot '../../tools/common/Guilda.Common.psm1') -Force

if (-not $IsWindows) { throw 'This sets up Claude Code on Windows; the Linux edition has its own paths.' }

function Invoke-Claude {
    param([string[]]$Arguments)
    $claude = Get-Command claude -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $claude) { throw 'claude is not on PATH: install Claude Code first (dev profile, or winget install Anthropic.ClaudeCode).' }
    $output = & $claude.Source @Arguments 2>&1
    [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = ($output | Out-String).Trim() }
}

if ($Scope -eq 'System') {
    $principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) -and -not $WhatIfPreference) {
        throw 'Run -Scope System from an elevated PowerShell: C:\Program Files\ClaudeCode is writable by administrators only.'
    }
    $managed = Get-GuildaClaudeManagedRoot
    $claudeMd = Join-Path $managed 'CLAUDE.md'
    $skillsDir = Join-Path $managed '.claude\skills'
    $skills = Get-GuildaSkill -Path (Join-Path $PSScriptRoot 'skills')
    $ours = (Test-Path -LiteralPath $claudeMd -PathType Leaf) -and (Test-GuildaClaudeMd -Text (Get-Content -Raw -LiteralPath $claudeMd))

    if ($Uninstall) {
        if ($ours -and $PSCmdlet.ShouldProcess($claudeMd, 'Remove the GuildaOS CLAUDE.md')) {
            Remove-Item -LiteralPath $claudeMd -Force
        }
        foreach ($skill in $skills) {
            $target = Join-Path $skillsDir $skill.Name
            if ((Test-Path -LiteralPath $target) -and $PSCmdlet.ShouldProcess($target, 'Remove the skill')) {
                Remove-Item -LiteralPath $target -Recurse -Force
            }
        }
        Write-GuildaLog -Component claude -Message "Removed the GuildaOS CLAUDE.md and skills from $managed"
        return
    }

    if ((Test-Path -LiteralPath $claudeMd -PathType Leaf) -and -not $ours) {
        throw "$claudeMd exists and was not installed by GuildaOS (an organisation policy?). Not overwriting it."
    }
    if ($PSCmdlet.ShouldProcess($claudeMd, 'Install the GuildaOS CLAUDE.md')) {
        $null = New-Item -ItemType Directory -Path $managed -Force
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'CLAUDE.md') -Destination $claudeMd -Force
    }
    foreach ($skill in $skills) {
        $target = Join-Path $skillsDir $skill.Name
        if ($PSCmdlet.ShouldProcess($target, 'Install the skill')) {
            if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force }
            $null = New-Item -ItemType Directory -Path $skillsDir -Force
            Copy-Item -LiteralPath $skill.Path -Destination $target -Recurse -Force
        }
    }
    Write-GuildaLog -Component claude -Message "Installed the GuildaOS CLAUDE.md and $(@($skills).Count) skills in $managed" `
        -Data @{ skills = @($skills.Name) }
    return
}

# -Scope User: the MCP registration, as the signed-in user.
$name = Get-GuildaMcpServerName
$existing = Invoke-Claude -Arguments @('mcp', 'get', $name)
if ($Uninstall) {
    if ($existing.ExitCode -eq 0 -and $PSCmdlet.ShouldProcess("MCP server '$name' (user scope)", 'claude mcp remove')) {
        $result = Invoke-Claude -Arguments @('mcp', 'remove', '--scope', 'user', $name)
        if ($result.ExitCode -ne 0) { throw "claude mcp remove failed: $($result.Output)" }
        Write-GuildaLog -Component claude -Message "Removed the MCP server '$name'"
    }
    return
}

if (-not $McpCommand) { $McpCommand = Resolve-GuildaMcpCommand }
if (-not $McpCommand) {
    throw 'guilda-mcp not found: install it (pip install -e src/guilda-mcp) next to guilda-core, or pass -McpCommand.'
}
$arguments = Get-GuildaMcpAddArgument -Command $McpCommand
if ($existing.ExitCode -eq 0) {
    if ($existing.Output.Contains($McpCommand)) { Write-Host "The MCP server '$name' is already registered."; return }
    # Re-register so the path follows the current environment.
    if ($PSCmdlet.ShouldProcess("MCP server '$name' (user scope)", 'claude mcp remove (to update it)')) {
        $null = Invoke-Claude -Arguments @('mcp', 'remove', '--scope', 'user', $name)
    }
}
if ($PSCmdlet.ShouldProcess("MCP server '$name' -> $McpCommand", 'claude ' + ($arguments -join ' '))) {
    $result = Invoke-Claude -Arguments $arguments
    if ($result.ExitCode -ne 0) { throw "claude mcp add failed: $($result.Output)" }
    Write-GuildaLog -Component claude -Message "Registered the MCP server '$name'" -Data @{ command = $McpCommand }
    Write-Host "Done. In Claude Code, /mcp shows '$name' and its tools."
}
