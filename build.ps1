# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
    GuildaOS build/test entry point (cross-platform PowerShell 7).
.PARAMETER Task
    Lint  : PSScriptAnalyzer on all PowerShell, shellcheck on all shell scripts, SPDX header check.
    Test  : Pester unit tests, pytest, dotnet test (GuildaPrivSvc and the UI client, with coverage gates),
            the Tauri chat window (svelte-check, Vitest, cargo fmt/clippy/test),
            the WinUI shell build (Windows) and shell tests.
    All   : Lint then Test (default).
.PARAMETER CI
    Writes NUnit XML test results to TestResults/ and fails on any finding.
#>
#Requires -Version 7.4
[CmdletBinding()]
param(
    [ValidateSet('All', 'Lint', 'Test')][string]$Task = 'All',
    [switch]$CI
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$script:CIMode = $CI.IsPresent
$failures = [System.Collections.Generic.List[string]]::new()

function Get-RepoFile {
    param([string[]]$Include)
    Get-ChildItem -Path $root -Recurse -File -Include $Include |
        # Match on the path relative to the repo: the CI checkout itself lives under .../work/...
        Where-Object { $_.FullName.Substring($root.Length) -notmatch '[\\/](\.git|node_modules|TestResults|out|work|bin|obj|target|dist)[\\/]' }
}

function Invoke-Lint {
    Write-Host '== PSScriptAnalyzer' -ForegroundColor Cyan
    if (-not (Get-Module -ListAvailable PSScriptAnalyzer)) {
        throw 'PSScriptAnalyzer is not installed: Install-Module PSScriptAnalyzer -Scope CurrentUser'
    }
    $settings = Join-Path $root 'PSScriptAnalyzerSettings.psd1'
    $findings = foreach ($f in Get-RepoFile -Include '*.ps1', '*.psm1', '*.psd1') {
        Invoke-ScriptAnalyzer -Path $f.FullName -Settings $settings
    }
    if ($findings) {
        $findings | Format-Table -AutoSize RuleName, Severity, ScriptName, Line, Message | Out-String -Width 200 | Write-Host
        $failures.Add("PSScriptAnalyzer: $(@($findings).Count) finding(s)")
    } else { Write-Host 'clean' -ForegroundColor Green }

    Write-Host '== shellcheck' -ForegroundColor Cyan
    $shells = @(Get-RepoFile -Include '*.sh')
    if (Get-Command shellcheck -ErrorAction SilentlyContinue) {
        & shellcheck -x @($shells.FullName)
        if ($LASTEXITCODE -ne 0) { $failures.Add('shellcheck') } else { Write-Host 'clean' -ForegroundColor Green }
    } elseif ($script:CIMode) { $failures.Add('shellcheck not installed') }
    else { Write-Warning 'shellcheck not installed; skipping' }

    Write-Host '== ruff (Python)' -ForegroundColor Cyan
    $py = @(Get-RepoFile -Include '*.py')
    if ($py.Count -eq 0) { Write-Host 'no Python files' }
    elseif (Get-Command ruff -ErrorAction SilentlyContinue) {
        & ruff check @($py.FullName)
        if ($LASTEXITCODE -ne 0) { $failures.Add('ruff') }
    } elseif ($script:CIMode) { $failures.Add('ruff not installed') }
    else { Write-Warning 'ruff not installed; skipping' }

    Write-Host '== mypy --strict (Python packages)' -ForegroundColor Cyan
    Invoke-PythonPackage -Module mypy -Arguments @('--strict', '.')

    Write-Host '== SPDX headers' -ForegroundColor Cyan
    $missing = Get-RepoFile -Include '*.ps1', '*.psm1', '*.sh', '*.py', '*.cs', '*.rs', '*.ts', '*.svelte' |
        Where-Object { -not (Select-String -LiteralPath $_.FullName -Pattern 'SPDX-License-Identifier:' -SimpleMatch -List) }
    if ($missing) {
        $missing | ForEach-Object { Write-Host "missing SPDX header: $($_.FullName.Substring($root.Length + 1))" }
        $failures.Add("SPDX: $(@($missing).Count) file(s) without header")
    } else { Write-Host 'clean' -ForegroundColor Green }
}

function Invoke-PythonPackage {
    # Runs a Python tool inside each package of src/ (guilda-core, guilda-cli...). The packages must be
    # installed first: pip install -e src/guilda-core[dev] -e src/guilda-cli -e src/guilda-mcp
    param([string]$Module, [string[]]$Arguments)
    $python = $env:GUILDA_PYTHON ?? $(if ($IsWindows) { 'python' } else { 'python3' })
    $packages = @(Get-ChildItem -Path (Join-Path $root 'src') -Filter 'pyproject.toml' -Recurse -Depth 1 -ErrorAction SilentlyContinue)
    if ($packages.Count -eq 0) { Write-Host 'no Python packages'; return }
    if (-not (Get-Command $python -ErrorAction SilentlyContinue)) {
        if ($script:CIMode) { $failures.Add("$Module`: $python not found") } else { Write-Warning "$python not found; skipping $Module" }
        return
    }
    & $python -c "import $Module, guilda_core" 2>$null
    if ($LASTEXITCODE -ne 0) {
        $msg = "$Module or the packages are not installed (pip install -e src/guilda-core[dev] -e src/guilda-cli -e src/guilda-mcp)"
        if ($script:CIMode) { $failures.Add($msg) } else { Write-Warning "$msg; skipping" }
        return
    }
    foreach ($p in $packages) {
        Push-Location $p.DirectoryName
        try {
            & $python -m $Module @Arguments
            if ($LASTEXITCODE -ne 0) { $failures.Add("$Module`: $($p.Directory.Name)") }
        } finally { Pop-Location }
    }
}

function Invoke-Native {
    # Run a native tool; a non-zero exit is recorded as a failure with its label.
    param([string]$Label, [string]$Command, [string[]]$Arguments)
    & $Command @Arguments
    if ($LASTEXITCODE -ne 0) { $failures.Add("$($Label): exit $LASTEXITCODE") }
}

function Invoke-TauriTest {
    # The Tauri chat window and the Explorer menu (ADR-0015): the Svelte front end (type check, Vitest with
    # a coverage gate, build), then the Rust crates (fmt, clippy, tests incl. the protocol conformance vectors).
    Write-Host '== Tauri chat window (npm + cargo)' -ForegroundColor Cyan
    $missing = @('npm', 'cargo') | Where-Object { -not (Get-Command $_ -ErrorAction SilentlyContinue) }
    if ($missing) {
        $msg = "$($missing -join ', ') not installed"
        if ($script:CIMode) { $failures.Add($msg) } else { Write-Warning "$msg; skipping the Tauri chat window" }
        return
    }
    Push-Location (Join-Path $root 'src/guilda-ui/tauri/app')
    try {
        Invoke-Native 'npm ci' 'npm' @('ci', '--no-audit', '--no-fund')
        Invoke-Native 'svelte-check' 'npm' @('run', 'check')
        Invoke-Native 'vitest' 'npm' @('test')
        Invoke-Native 'vite build' 'npm' @('run', 'build')
    } finally { Pop-Location }
    # The Tauri workspace, then the Explorer menu's COM DLL (Windows-only code; elsewhere only its pure parts).
    foreach ($crate in 'src/guilda-ui/tauri', 'src/guilda-ui/explorer') {
        Push-Location (Join-Path $root $crate)
        try {
            Invoke-Native "cargo fmt ($crate)" 'cargo' @('fmt', '--all', '--check')
            Invoke-Native "cargo clippy ($crate)" 'cargo' @('clippy', '--workspace', '--all-targets', '--locked', '--', '-D', 'warnings')
            Invoke-Native "cargo test ($crate)" 'cargo' @('test', '--workspace', '--locked')
        } finally { Pop-Location }
    }
    if ($IsWindows) {
        Push-Location (Join-Path $root 'src/guilda-ui/explorer')
        try { Invoke-Native 'cargo build (guilda_explorer.dll)' 'cargo' @('build', '--release', '--locked') } finally { Pop-Location }
    }
}

function Invoke-Test {
    Write-Host '== Pester' -ForegroundColor Cyan
    $pester = Get-Module -ListAvailable Pester | Sort-Object Version -Descending | Select-Object -First 1
    if (-not $pester -or $pester.Version -lt [version]'5.6.0') {
        throw 'Pester 5.6+ is required: Install-Module Pester -MinimumVersion 5.6 -Scope CurrentUser -SkipPublisherCheck'
    }
    Import-Module $pester -Force
    $config = New-PesterConfiguration
    $config.Run.Path = Join-Path $root 'tests/unit'
    $config.Run.PassThru = $true
    $config.Output.Verbosity = if ($script:CIMode) { 'Detailed' } else { 'Normal' }
    if ($script:CIMode) {
        $config.TestResult.Enabled = $true
        $config.TestResult.OutputPath = Join-Path $root 'TestResults/pester.xml'
    }
    $result = Invoke-Pester -Configuration $config
    if ($result.FailedCount -gt 0 -or $result.Result -ne 'Passed') { $failures.Add("Pester: $($result.FailedCount) failed") }

    Write-Host '== pytest (Python packages)' -ForegroundColor Cyan
    Invoke-PythonPackage -Module pytest -Arguments @('-q')

    Write-Host '== dotnet test (GuildaPrivSvc and the UI client, coverage gate 90 %)' -ForegroundColor Cyan
    if (-not (Get-Command dotnet -ErrorAction SilentlyContinue)) {
        if ($script:CIMode) { $failures.Add('dotnet not installed') } else { Write-Warning 'dotnet SDK 10 not installed; skipping' }
    } else {
        $env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'
        $env:DOTNET_NOLOGO = '1'
        foreach ($solution in @('src/guilda-privsvc/Guilda.PrivSvc.slnx', 'src/guilda-ui/winui/Guilda.Ui.slnx')) {
            $path = Join-Path $root $solution
            # From the solution folder, so its global.json picks the SDK 10 band and the testing platform runner.
            Push-Location (Split-Path -Parent $path)
            try {
                & dotnet --version
                # Build everything (warnings are errors), then run the tests with their coverage gates.
                & dotnet build $path
                if ($LASTEXITCODE -ne 0) { $failures.Add("dotnet build $($solution): exit $LASTEXITCODE") }
                & dotnet test --solution $path
                if ($LASTEXITCODE -ne 0) { $failures.Add("dotnet test $($solution): exit $LASTEXITCODE") }
            } finally { Pop-Location }
        }
        if ($IsWindows) {
            # The WinUI 3 shell needs the Windows-only XAML compiler.
            Write-Host '== dotnet build (WinUI shell, x64)' -ForegroundColor Cyan
            Push-Location (Join-Path $root 'src/guilda-ui/winui')
            try {
                & dotnet build 'src/Guilda.Ui.Shell/Guilda.Ui.Shell.csproj' -c Release -p:Platform=x64
                if ($LASTEXITCODE -ne 0) { $failures.Add("dotnet build WinUI shell: exit $LASTEXITCODE") }
            } finally { Pop-Location }
        }
    }

    Invoke-TauriTest

    Write-Host '== shell tests' -ForegroundColor Cyan
    if ($IsWindows) {
        Write-Warning 'shell tests run on Linux/macOS only; skipping'
    } else {
        foreach ($t in Get-ChildItem -Path (Join-Path $root 'tests/shell') -Filter '*.test.sh') {
            & bash $t.FullName
            if ($LASTEXITCODE -ne 0) { $failures.Add("shell: $($t.Name)") }
        }
    }
}

if ($Task -in 'All', 'Lint') { Invoke-Lint }
if ($Task -in 'All', 'Test') { Invoke-Test }

if ($failures.Count -gt 0) {
    Write-Host "`nFAILED:" -ForegroundColor Red
    $failures | ForEach-Object { Write-Host " - $_" -ForegroundColor Red }
    exit 1
}
Write-Host "`nAll checks passed." -ForegroundColor Green
