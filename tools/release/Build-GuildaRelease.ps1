# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
    Builds a GuildaOS release on Windows (W10, ADR-0019). The release workflow runs it in three steps,
    with signing between Stage and Complete.
.DESCRIPTION
    Components  builds each component into <Out>\components:
                  privsvc     dotnet publish GuildaPrivSvc (framework-dependent, win-x64)
                  shell       dotnet publish the WinUI shell (self-contained, win-x64)
                  chat        the Tauri window (npm ci, tauri build --no-bundle): guilda-chat.exe
                  wheelhouse  wheels of guilda-core, guilda-cli, guilda-mcp and their dependencies (hash-locked), built by
                              the Python running this script, plus python-version.txt
    Stage       copies the layer and the components into <Out>\GuildaOS-<version>-win-x64
    Complete    writes manifest.json (after signing), the zip, SHA256SUMS and release-notes.md
.EXAMPLE
    pwsh tools/release/Build-GuildaRelease.ps1 -Step Components, Stage, Complete -Out out/release
#>
#Requires -Version 7.4
[CmdletBinding(SupportsShouldProcess)]
param(
    [ValidateSet('Components', 'Stage', 'Complete')][string[]]$Step = @('Components', 'Stage', 'Complete'),
    [string]$Out = (Join-Path $PSScriptRoot '../../out/release'),
    [string]$GitCommit = '',
    # Set by the workflow when the Stage folder was signed.
    [switch]$Signed
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
Import-Module (Join-Path $PSScriptRoot 'Guilda.Release.psm1') -Force
$null = New-Item -ItemType Directory -Path $Out -Force
$Out = (Resolve-Path $Out).Path
$components = Join-Path $Out 'components'
$componentPath = @{
    PrivSvc = Join-Path $components 'privsvc'; Shell = Join-Path $components 'shell'
    Chat = Join-Path $components 'chat'; Wheelhouse = Join-Path $components 'wheelhouse'
}
$version = Get-GuildaReleaseVersion -Root $root

function Invoke-Native {
    param([string]$What, [string]$FilePath, [string[]]$Arguments, [string]$WorkingDirectory = $root)
    Write-Host "== $What" -ForegroundColor Cyan
    Push-Location $WorkingDirectory
    try {
        & $FilePath @Arguments
        if ($LASTEXITCODE -ne 0) { throw "$What failed (exit code $LASTEXITCODE)." }
    } finally { Pop-Location }
}

if ('Components' -in $Step -and $PSCmdlet.ShouldProcess($components, "Build the components of GuildaOS $version")) {
    if (-not $IsWindows) { throw 'The release components build on Windows (WinUI, GuildaPrivSvc, the Tauri window for Windows).' }
    if (Test-Path -LiteralPath $components) { Remove-Item -LiteralPath $components -Recurse -Force }
    Invoke-Native 'GuildaPrivSvc' 'dotnet' @('publish', 'src/guilda-privsvc/src/Guilda.PrivSvc', '-c', 'Release', '-r', 'win-x64',
        '--self-contained', 'false', '-o', $componentPath.PrivSvc)
    Invoke-Native 'WinUI shell' 'dotnet' @('publish', 'src/guilda-ui/winui/src/Guilda.Ui.Shell', '-c', 'Release', '-r', 'win-x64',
        '-p:Platform=x64', '-o', $componentPath.Shell)
    $app = Join-Path $root 'src/guilda-ui/tauri/app'
    Invoke-Native 'Tauri front end (npm ci)' 'npm' @('ci', '--no-audit', '--no-fund') $app
    # --no-bundle: the exe only (the bundle has its own installer). tauri build sets the production protocol.
    Invoke-Native 'Tauri chat window' 'npx' @('--no-install', 'tauri', 'build', '--no-bundle', '--', '--locked') $app
    $null = New-Item -ItemType Directory -Path $componentPath.Chat -Force
    Copy-Item -LiteralPath (Join-Path $root 'src/guilda-ui/tauri/target/release/guilda-chat.exe') -Destination $componentPath.Chat
    # The dependencies come only from the hash lock, as published binary wheels (ADR-0020): pip refuses any
    # file whose SHA-256 is not in the lock, and no third-party source is built here.
    $lock = Join-Path $root 'tools/release/wheelhouse/requirements.txt'
    Invoke-Native 'Wheelhouse lock check' 'python' @((Join-Path $root 'tools/release/check_wheelhouse_lock.py'))
    $target = [regex]::Match((Get-Content -Raw -LiteralPath $lock), '(?m)^# target: cpython (3\.\d{1,2}) win_amd64$').Groups[1].Value
    $py = (& python -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")').Trim()
    if ($py -ne $target) { throw "The wheelhouse lock is for Python $target; this build runs Python $py." }
    Invoke-Native 'Wheelhouse (locked dependencies)' 'python' @('-m', 'pip', 'wheel', '--wheel-dir', $componentPath.Wheelhouse,
        '--no-cache-dir', '--require-hashes', '--only-binary', ':all:', '--no-deps', '-r', $lock)
    # GuildaOS's own packages, from this source tree (their dependencies are the locked wheels above).
    Invoke-Native 'Wheelhouse (GuildaOS packages)' 'python' @('-m', 'pip', 'wheel', '--wheel-dir', $componentPath.Wheelhouse,
        '--no-cache-dir', '--no-deps', 'src/guilda-core', 'src/guilda-cli', 'src/guilda-mcp')
    Set-Content -LiteralPath (Join-Path $componentPath.Wheelhouse 'python-version.txt') -Value $py -Encoding utf8NoBOM
}

$stageFile = Join-Path $Out 'stage.json'
if ('Stage' -in $Step) {
    $stage = New-GuildaReleaseStage -ComponentPath $componentPath -OutputDirectory $Out -Root $root
    if ($stage) {
        $stage | ConvertTo-Json | Set-Content -LiteralPath $stageFile -Encoding utf8NoBOM
        Write-Host "Staged: $($stage.Folder)"
        # For the workflow's signing and upload steps.
        if ($env:GITHUB_OUTPUT) { "stage=$($stage.Folder)" | Add-Content -LiteralPath $env:GITHUB_OUTPUT }
    }
}

if ('Complete' -in $Step) {
    if (-not (Test-Path -LiteralPath $stageFile)) { throw 'Run -Step Stage first.' }
    $stage = Get-Content -Raw -LiteralPath $stageFile | ConvertFrom-Json
    $bundle = Complete-GuildaReleaseBundle -Stage $stage -GitCommit $GitCommit -Signed:$Signed
    if ($bundle) {
        Get-GuildaChangelogSection -Version $version -Path (Join-Path $root 'CHANGELOG.md') |
            Set-Content -LiteralPath (Join-Path $Out 'release-notes.md') -Encoding utf8NoBOM
        Write-Host "Bundle: $($bundle.Zip) ($($bundle.Sha256))"
        if ($env:GITHUB_OUTPUT) {
            "zip=$($bundle.Zip)" | Add-Content -LiteralPath $env:GITHUB_OUTPUT
            "version=$version" | Add-Content -LiteralPath $env:GITHUB_OUTPUT
            "prerelease=$(if ($version -match '-') { 'true' } else { 'false' })" | Add-Content -LiteralPath $env:GITHUB_OUTPUT
        }
    }
}
