# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
    GuildaOS build/test entry point (cross-platform PowerShell 7).
.PARAMETER Task
    Lint  : PSScriptAnalyzer on all PowerShell, shellcheck on all shell scripts, SPDX header check.
    Test  : Pester unit tests and shell tests.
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
    # Match on the path relative to the repository: the checkout itself may live under a folder
    # such as /home/runner/work/ on CI runners.
    Get-ChildItem -Path $root -Recurse -File -Include $Include |
        Where-Object { [IO.Path]::GetRelativePath($root, $_.FullName) -notmatch '^(\.git|node_modules|TestResults|out|work)[\\/]|[\\/](\.git|node_modules)[\\/]' }
}

function Invoke-Lint {
    Write-Host '== PSScriptAnalyzer' -ForegroundColor Cyan
    if (-not (Get-Module -ListAvailable PSScriptAnalyzer)) {
        throw 'PSScriptAnalyzer is not installed: Install-Module PSScriptAnalyzer -Scope CurrentUser'
    }
    $settings = Join-Path $root 'PSScriptAnalyzerSettings.psd1'
    $psFiles = @(Get-RepoFile -Include '*.ps1', '*.psm1', '*.psd1')
    if ($psFiles.Count -eq 0) { throw 'No PowerShell files found: file discovery is broken.' }
    Write-Host "$($psFiles.Count) files"
    $findings = foreach ($f in $psFiles) {
        Invoke-ScriptAnalyzer -Path $f.FullName -Settings $settings
    }
    if ($findings) {
        $findings | Format-Table -AutoSize RuleName, Severity, ScriptName, Line, Message | Out-String -Width 200 | Write-Host
        $failures.Add("PSScriptAnalyzer: $(@($findings).Count) finding(s)")
    } else { Write-Host 'clean' -ForegroundColor Green }

    Write-Host '== shellcheck' -ForegroundColor Cyan
    $shells = @(Get-RepoFile -Include '*.sh')
    if ($shells.Count -eq 0) { $failures.Add('shellcheck: no shell scripts found (file discovery broken?)') }
    elseif (Get-Command shellcheck -ErrorAction SilentlyContinue) {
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

    Write-Host '== SPDX headers' -ForegroundColor Cyan
    $missing = Get-RepoFile -Include '*.ps1', '*.psm1', '*.sh', '*.py', '*.cs', '*.rs', '*.ts' |
        Where-Object { -not (Select-String -LiteralPath $_.FullName -Pattern 'SPDX-License-Identifier:' -SimpleMatch -List) }
    if ($missing) {
        $missing | ForEach-Object { Write-Host "missing SPDX header: $($_.FullName.Substring($root.Length + 1))" }
        $failures.Add("SPDX: $(@($missing).Count) file(s) without header")
    } else { Write-Host 'clean' -ForegroundColor Green }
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
