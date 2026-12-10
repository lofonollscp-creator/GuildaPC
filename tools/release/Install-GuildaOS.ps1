# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
    Installs, updates or removes GuildaOS from an unpacked release bundle (W10, ADR-0019).
.DESCRIPTION
    Run it from the bundle folder, elevated, in a test VM first. It:
      1. checks the bundle: every file against manifest.json (and nothing else there), and, for a signed
         release, a valid Authenticode signature from a single publisher on every GuildaOS binary and script;
      2. installs the chosen components (see -Component; dependencies are added):
           Layer      provisioning, builder and helpers in %ProgramFiles%\GuildaOS (admin-only)
           Runtime    a Python environment in %ProgramFiles%\GuildaOS\runtime with guilda-core, guilda and
                      guilda-mcp from the bundle's wheels only (no download), and %ProgramFiles%\GuildaOS\bin
                      on the machine PATH
           PrivSvc    GuildaPrivSvc, through provisioning\privsvc\Install-GuildaPrivSvc.ps1
           Shell      the WinUI shell in %ProgramFiles%\GuildaOS\shell and a Start menu shortcut
           Terminal   the GuildaAI module in %ProgramFiles%\PowerShell\Modules
           Chat       the Tauri chat window (optional)
           ClaudeCode Claude Code integration, system scope (optional)
      3. records what it installed in %ProgramFiles%\GuildaOS\install.json, and puts Update-GuildaOS.ps1
         (the elevated half of 'guilda update') next to it.
    Installing a newer bundle over an older one updates it. Your data is never touched: the assistant's
    settings and history, the journal and audit log, the W9 overlay and your local package repository.
    It needs PowerShell 7.4 and, for the runtime, Python of the version the wheels were built for
    (wheelhouse\python-version.txt), installed for all users: the dev profile installs it, or use
    -InstallPython.
.EXAMPLE
    .\Install-GuildaOS.ps1 -WhatIf
.EXAMPLE
    .\Install-GuildaOS.ps1 -Component Runtime, Shell, Chat -Member alice
.EXAMPLE
    .\Install-GuildaOS.ps1 -Uninstall
#>
#Requires -Version 7.4
[CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'Install')]
param(
    [Parameter(ParameterSetName = 'Install')]
    [ValidateSet('Layer', 'Runtime', 'PrivSvc', 'Shell', 'Terminal', 'Chat', 'ClaudeCode')][string[]]$Component = @(),
    # Who may use GuildaPrivSvc (members of GuildaUsers). Default: the user running this.
    [Parameter(ParameterSetName = 'Install')][string[]]$Member = @($env:USERNAME),
    # A specific python.exe to build the runtime from (it must be the wheelhouse's version).
    [Parameter(ParameterSetName = 'Install')][string]$PythonPath,
    # Install the needed Python for all users with winget when it is missing.
    [Parameter(ParameterSetName = 'Install')][switch]$InstallPython,
    # Install an older version over a newer one (the default refuses).
    [Parameter(ParameterSetName = 'Install')][switch]$AllowDowngrade,
    [Parameter(Mandatory, ParameterSetName = 'Uninstall')][switch]$Uninstall
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$bundle = $PSScriptRoot
Import-Module (Join-Path $bundle 'Guilda.Bundle.psm1') -Force
Import-Module (Join-Path $bundle 'layer/tools/common/Guilda.Common.psm1') -Force

if (-not $IsWindows) { throw 'GuildaOS installs on Windows 11 (in a VM first).' }
if (-not (Test-GuildaIsAdministrator)) { throw 'Run this from an elevated PowerShell 7.' }

$root = Join-Path $env:ProgramFiles 'GuildaOS'
$bin = Join-Path $root 'bin'
$runtime = Join-Path $root 'runtime'
$stateFile = Join-Path $root 'install.json'
$programs = Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs\GuildaOS'

function Write-Step { param([string]$Text) Write-Host "== $Text" -ForegroundColor Cyan }

function Copy-GuildaFolder {
    # Replaces a program folder: a fresh copy next to it, then a swap, so a failed copy leaves the old one.
    param([string]$From, [string]$To)
    $new = "$To.new"
    if (Test-Path -LiteralPath $new) { Remove-Item -LiteralPath $new -Recurse -Force }
    Copy-Item -LiteralPath $From -Destination $new -Recurse -Force
    if (Test-Path -LiteralPath $To) { Remove-Item -LiteralPath $To -Recurse -Force }
    Move-Item -LiteralPath $new -Destination $To
}

function New-GuildaShortcut {
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$Name, [string]$Target, [string]$Arguments = '')
    if (-not $PSCmdlet.ShouldProcess((Join-Path $programs "$Name.lnk"), "Create a Start menu shortcut to $Target")) { return }
    $null = New-Item -ItemType Directory -Path $programs -Force
    $shell = New-Object -ComObject WScript.Shell
    $link = $shell.CreateShortcut((Join-Path $programs "$Name.lnk"))
    $link.TargetPath = $Target
    $link.Arguments = $Arguments
    $link.WorkingDirectory = Split-Path -Parent $Target
    $link.Save()
}

function Set-GuildaMachinePath {
    [CmdletBinding(SupportsShouldProcess)]
    param([switch]$Remove)
    if (-not $PSCmdlet.ShouldProcess('machine PATH', "$(if ($Remove) { 'Remove' } else { 'Add' }) $bin")) { return }
    $current = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $wanted = Get-GuildaPathValue -Current $current -Folder $bin -Remove:$Remove
    if ($wanted -ne $current) { [Environment]::SetEnvironmentVariable('Path', $wanted, 'Machine') }
}

function Find-GuildaPython {
    param([string]$Version, [string]$Preferred)
    $candidates = [Collections.Generic.List[string]]::new()
    if ($Preferred) { $candidates.Add($Preferred) }
    $candidates.Add((Join-Path $env:ProgramFiles ('Python' + $Version.Replace('.', '') + '\python.exe')))
    $launcher = Join-Path $env:SystemRoot 'py.exe'
    if (Test-Path -LiteralPath $launcher) {
        $found = & $launcher "-$Version" -c 'import sys; print(sys.executable)' 2>$null
        if ($LASTEXITCODE -eq 0 -and $found) { $candidates.Add("$found".Trim()) }
    }
    foreach ($c in $candidates) {
        if (-not (Test-Path -LiteralPath $c -PathType Leaf)) { continue }
        # A per-user Python would leave the machine-wide runtime depending on one user's profile.
        if ($c.StartsWith($env:LOCALAPPDATA, [StringComparison]::OrdinalIgnoreCase)) { continue }
        $have = & $c -c 'import platform; print(platform.python_version())'
        if ($LASTEXITCODE -eq 0 -and (Test-GuildaWheelhousePython -Wheelhouse (Join-Path $bundle 'wheelhouse') -PythonVersion "$have")) { return $c }
    }
    $null
}

function Invoke-Checked {
    param([string]$FilePath, [string[]]$Arguments)
    & $FilePath @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$FilePath failed with exit code $LASTEXITCODE." }
}

# ---- Uninstall ------------------------------------------------------------------------------------------
if ($Uninstall) {
    $state = if (Test-Path -LiteralPath $stateFile) { Get-Content -Raw -LiteralPath $stateFile | ConvertFrom-Json } else { $null }
    $installed = if ($state) { @($state.components) } else { @() }
    if ('ClaudeCode' -in $installed -and $PSCmdlet.ShouldProcess('Claude Code', 'Remove the GuildaOS integration')) {
        & (Join-Path $root 'provisioning/claude/Install-GuildaClaudeCode.ps1') -Scope System -Uninstall
    }
    if ('PrivSvc' -in $installed -and $PSCmdlet.ShouldProcess('GuildaPrivSvc', 'Uninstall (journal, audit log and overlay are kept)')) {
        & (Join-Path $root 'provisioning/privsvc/Install-GuildaPrivSvc.ps1') -Uninstall
    }
    if ($PSCmdlet.ShouldProcess($root, 'Remove the GuildaOS programs, shortcuts and PATH entry')) {
        Set-GuildaMachinePath -Remove
        $module = Join-Path $env:ProgramFiles 'PowerShell\Modules\GuildaAI'
        if ('Terminal' -in $installed -and (Test-Path -LiteralPath $module)) { Remove-Item -LiteralPath $module -Recurse -Force }
        if (Test-Path -LiteralPath $programs) { Remove-Item -LiteralPath $programs -Recurse -Force }
        foreach ($d in 'bin', 'runtime', 'runtime.old', 'shell', 'chat', 'provisioning', 'builder', 'tools', 'PSScriptAnalyzerSettings.psd1', 'Update-GuildaOS.ps1', 'install.json') {
            $p = Join-Path $root $d
            if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Recurse -Force }
        }
        if ((Test-Path -LiteralPath $root) -and -not (Get-ChildItem -LiteralPath $root -Force)) { Remove-Item -LiteralPath $root -Force }
        Write-GuildaLog -Component install -Message 'GuildaOS removed; user data kept' -Data @{ components = $installed }
    }
    return
}

# ---- Check the bundle -----------------------------------------------------------------------------------
Write-Step 'Checking the bundle'
$check = Test-GuildaBundle -Path $bundle
if (-not $check.Ok) { throw "This bundle does not match its manifest. Do not install it:`n - $($check.Problems -join "`n - ")" }
$manifest = $check.Manifest
$version = $manifest.version
if ($manifest.signed) {
    $sig = Test-GuildaBundleSignature -Path $bundle -Component @($manifest.components)
    if (-not $sig.Ok) { throw "The release says it is signed, but:`n - $($sig.Problems -join "`n - ")" }
    Write-Host "Signed by $($sig.Subject)"
} else {
    Write-Warning ('This release is not code-signed (ADR-0019). Check the SHA-256 of the zip against SHA256SUMS and, with the ' +
        'GitHub CLI, its build attestation: gh attestation verify <zip> --repo <owner>/<repo>')
}
$current = if (Test-Path -LiteralPath $stateFile) { Get-Content -Raw -LiteralPath $stateFile | ConvertFrom-Json } else { $null }
$subject = if ($manifest.signed) { $sig.Subject } else { $null }
$path = Test-GuildaUpgradePath -Installed $current -Version $version -Subject $subject -AllowDowngrade:$AllowDowngrade
if (-not $path.Ok) { throw "Not installing GuildaOS $($version):`n - $($path.Problems -join "`n - ")" }

$chosen = Resolve-GuildaInstallComponent -Requested $Component
foreach ($c in $chosen) {
    $needs = @{ PrivSvc = 'PrivSvc'; Shell = 'Shell'; Chat = 'Chat'; Runtime = 'Wheelhouse' }
    if ($needs.ContainsKey($c) -and $needs[$c] -notin @($manifest.components)) { throw "This bundle has no $($needs[$c]) component, needed by $c." }
}
Write-Host "GuildaOS $version - installing: $($chosen -join ', ')"

# ---- Layer ----------------------------------------------------------------------------------------------
Write-Step 'Layer'
Import-Module (Join-Path $bundle 'layer/provisioning/privsvc/Guilda.PrivSvc.psm1') -Force
if ($PSCmdlet.ShouldProcess($root, 'Copy the provisioning engine, profiles, builder and helpers')) {
    $null = New-Item -ItemType Directory -Path $root -Force
    foreach ($item in Get-GuildaPrivSvcLayerItem) {
        $from = Join-Path $bundle "layer/$item"
        $to = Join-Path $root $item
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $to) -Force
        if (Test-Path -LiteralPath $from -PathType Container) { Copy-GuildaFolder -From $from -To $to } else { Copy-Item -LiteralPath $from -Destination $to -Force }
        if (-not (Test-GuildaPrivSvcAclAdminOnlyWrite -Sddl (Get-Acl -LiteralPath $to).Sddl)) { throw "$to is writable by non-administrators: check the ACL of $root." }
    }
    # The elevated half of 'guilda update'; it must stay admin-only like the rest.
    Copy-Item -LiteralPath (Join-Path $bundle 'Update-GuildaOS.ps1') -Destination (Join-Path $root 'Update-GuildaOS.ps1') -Force
}

# ---- Runtime --------------------------------------------------------------------------------------------
if ('Runtime' -in $chosen) {
    Write-Step 'Runtime (guilda-core, guilda, guilda-mcp)'
    $wheelhouse = Join-Path $bundle 'wheelhouse'
    $pyVersion = Get-GuildaWheelhousePython -Wheelhouse $wheelhouse
    $python = Find-GuildaPython -Version $pyVersion -Preferred $PythonPath
    if (-not $python -and $InstallPython -and $PSCmdlet.ShouldProcess("Python $pyVersion", 'Install for all users with winget')) {
        Invoke-Checked 'winget' @('install', '--id', "Python.Python.$pyVersion", '--exact', '--scope', 'machine', '--silent',
            '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity')
        $python = Find-GuildaPython -Version $pyVersion -Preferred $PythonPath
    }
    if (-not $python) {
        if ($WhatIfPreference) { Write-Warning "Python $pyVersion for all users was not found; the real run needs it (-InstallPython)." }
        else { throw "Python $pyVersion for all users was not found. Apply the dev profile, run: winget install Python.Python.$pyVersion --scope machine, or pass -InstallPython." }
    }
    $pep440 = (Get-ChildItem -LiteralPath $wheelhouse -Filter 'guilda_cli-*.whl' | Select-Object -First 1).Name -replace '^guilda_cli-([^-]+)-.*$', '$1'
    if ($python -and $PSCmdlet.ShouldProcess($runtime, "Create a Python $pyVersion environment with guilda-cli and guilda-mcp $pep440 from the bundle's wheels")) {
        # Built in place (console launchers hold the environment's absolute path); the previous runtime
        # is kept aside and put back if anything fails.
        $old = "$runtime.old"
        if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Recurse -Force }
        if (Test-Path -LiteralPath $runtime) { Move-Item -LiteralPath $runtime -Destination $old }
        try {
            Invoke-Checked $python @('-I', '-m', 'venv', $runtime)
            # --no-index: only the bundle's wheels, already checked against manifest.json. No download.
            Invoke-Checked (Join-Path $runtime 'Scripts\python.exe') @('-I', '-m', 'pip', 'install', '--no-index', '--no-cache-dir',
                '--disable-pip-version-check', '--find-links', $wheelhouse, "guilda-cli==$pep440", "guilda-mcp==$pep440")
        } catch {
            if (Test-Path -LiteralPath $runtime) { Remove-Item -LiteralPath $runtime -Recurse -Force }
            if (Test-Path -LiteralPath $old) { Move-Item -LiteralPath $old -Destination $runtime }
            throw
        }
        if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Recurse -Force }
        $null = New-Item -ItemType Directory -Path $bin -Force
        foreach ($exe in 'guilda.exe', 'guilda-mcp.exe', 'guilda-core.exe') {
            Copy-Item -LiteralPath (Join-Path $runtime "Scripts\$exe") -Destination (Join-Path $bin $exe) -Force
        }
        Set-GuildaMachinePath
    }
}

# ---- PrivSvc --------------------------------------------------------------------------------------------
if ('PrivSvc' -in $chosen) {
    Write-Step 'GuildaPrivSvc'
    & (Join-Path $bundle 'layer/provisioning/privsvc/Install-GuildaPrivSvc.ps1') -SourcePath (Join-Path $bundle 'privsvc') `
        -LayerSourcePath (Join-Path $bundle 'layer') -Member $Member -WhatIf:$WhatIfPreference
}

# ---- Shell ----------------------------------------------------------------------------------------------
if ('Shell' -in $chosen) {
    Write-Step 'Shell (tray, Ctrl+Alt+Space, chat window)'
    if ($PSCmdlet.ShouldProcess((Join-Path $root 'shell'), 'Copy the WinUI shell and add a Start menu shortcut')) {
        Get-Process GuildaShell -ErrorAction SilentlyContinue | Stop-Process -Force
        Copy-GuildaFolder -From (Join-Path $bundle 'shell') -To (Join-Path $root 'shell')
        New-GuildaShortcut -Name 'Guilda' -Target (Join-Path $root 'shell\GuildaShell.exe')
    }
}

# ---- Terminal -------------------------------------------------------------------------------------------
if ('Terminal' -in $chosen) {
    Write-Step 'Terminal (GuildaAI module)'
    $module = Join-Path $env:ProgramFiles 'PowerShell\Modules\GuildaAI'
    if ($PSCmdlet.ShouldProcess($module, 'Install the GuildaAI module for all users')) {
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $module) -Force
        Copy-GuildaFolder -From (Join-Path $bundle 'modules/GuildaAI') -To $module
    }
}

# ---- Chat -----------------------------------------------------------------------------------------------
if ('Chat' -in $chosen) {
    Write-Step 'Chat window (Tauri)'
    if ($PSCmdlet.ShouldProcess((Join-Path $root 'chat'), 'Copy the Tauri chat window and add a Start menu shortcut')) {
        Get-Process guilda-chat -ErrorAction SilentlyContinue | Stop-Process -Force
        Copy-GuildaFolder -From (Join-Path $bundle 'chat') -To (Join-Path $root 'chat')
        New-GuildaShortcut -Name 'Guilda chat (Tauri)' -Target (Join-Path $root 'chat\guilda-chat.exe')
    }
}

# ---- Claude Code ----------------------------------------------------------------------------------------
if ('ClaudeCode' -in $chosen) {
    Write-Step 'Claude Code integration'
    & (Join-Path $root 'provisioning/claude/Install-GuildaClaudeCode.ps1') -Scope System -McpCommand (Join-Path $bin 'guilda-mcp.exe') -WhatIf:$WhatIfPreference
}

# ---- Record ---------------------------------------------------------------------------------------------
if ($PSCmdlet.ShouldProcess($stateFile, "Record GuildaOS $version")) {
    $previous = if (Test-Path -LiteralPath $stateFile) { @((Get-Content -Raw -LiteralPath $stateFile | ConvertFrom-Json).components) } else { @() }
    [ordered]@{
        schemaVersion = 1; version = $version; gitCommit = $manifest.gitCommit; signed = [bool]$manifest.signed; publisher = $subject
        components = @(@($previous) + @($chosen) | Sort-Object -Unique); installedUtc = (Get-Date).ToUniversalTime().ToString('o')
    } | ConvertTo-Json | Set-Content -LiteralPath $stateFile -Encoding utf8NoBOM
    Write-GuildaLog -Component install -Message "GuildaOS $version installed" -Data @{ components = $chosen; signed = [bool]$manifest.signed }
    Write-Host ''
    Write-Host "GuildaOS $version is installed. Open a new terminal for 'guilda'; sign out and back in if you were added to GuildaUsers." -ForegroundColor Green
}
