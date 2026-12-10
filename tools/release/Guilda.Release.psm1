# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
    GuildaOS releases (W10, ADR-0019): one version for every component, the release bundle, its checksums
    and its manifest.
.DESCRIPTION
    The version lives in the VERSION file at the repository root (SemVer, e.g. 1.0.0-rc.1). Each ecosystem
    writes it its own way: PEP 440 for Python (1.0.0rc1), SemVer for Rust, npm, Tauri and .NET, and a
    numeric ModuleVersion plus a Prerelease label for PowerShell. Set-GuildaVersion writes them all;
    Test-GuildaVersionConsistency (run by the tests) reports any file that drifted.

    New-GuildaReleaseBundle puts the components CI built next to the repository's layer, writes
    manifest.json (every file with its SHA-256) and zips the folder. The bundle's own checker and installer
    (Guilda.Bundle.psm1, Install-GuildaOS.ps1) travel inside it.
#>
#Requires -Version 7.4
Set-StrictMode -Version Latest

Import-Module (Join-Path $PSScriptRoot 'Guilda.Bundle.psm1')

$script:SemVerPattern = '^(?<core>(0|[1-9]\d{0,3})\.(0|[1-9]\d{0,3})\.(0|[1-9]\d{0,4}))(-(?<label>alpha|beta|rc)\.(?<n>[1-9]\d{0,2}))?$'

function Test-GuildaReleaseVersion {
    <# .SYNOPSIS True when the text is a GuildaOS release version: MAJOR.MINOR.PATCH, optionally -alpha.N, -beta.N or -rc.N. #>
    [OutputType([bool])]
    param([AllowEmptyString()][string]$Version)
    $Version -cmatch $script:SemVerPattern
}

function ConvertTo-GuildaVersionFormat {
    <#
    .SYNOPSIS
        Writes a release version the way one ecosystem expects it.
    .DESCRIPTION
        SemVer  1.0.0-rc.1   (Cargo, npm, Tauri, .NET <Version>)
        Pep440  1.0.0rc1     (Python packages; alpha/beta become a/b)
        Module  1.0.0        (PowerShell ModuleVersion; the label goes to PSData.Prerelease)
        Label   rc1          (PowerShell PSData.Prerelease; empty for a final release)
        Msix    1.0.0.0      (package manifests: four numbers, no label)
    #>
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Version,
        [Parameter(Mandatory)][ValidateSet('SemVer', 'Pep440', 'Module', 'Label', 'Msix')][string]$Format
    )
    if ($Version -cnotmatch $script:SemVerPattern) { throw "Not a GuildaOS release version: '$Version' (expected e.g. 1.0.0 or 1.0.0-rc.1)." }
    $core = $Matches['core']
    $label = if ($Matches.ContainsKey('label')) { $Matches['label'] } else { '' }
    $n = if ($Matches.ContainsKey('n')) { $Matches['n'] } else { '' }
    switch ($Format) {
        'SemVer' { $Version }
        'Pep440' { if ($label) { $core + @{ alpha = 'a'; beta = 'b'; rc = 'rc' }[$label] + $n } else { $core } }
        'Module' { $core }
        'Label' { if ($label) { "$label$n" } else { '' } }
        'Msix' { "$core.0" }
    }
}

function Get-GuildaVersionTarget {
    <#
    .SYNOPSIS
        Every place a component carries the release version: the file, a regex whose group 'v' is the
        version, how many times it must match, and the format written there.
    #>
    [OutputType([object[]])]
    param()
    $t = {
        param($Path, $Pattern, $Format, $Count = 1)
        [pscustomobject]@{ Path = $Path; Pattern = $Pattern; Format = $Format; Count = $Count }
    }
    @(
        & $t 'src/guilda-core/pyproject.toml' '(?m)^version = "(?<v>[^"]+)"' 'Pep440'
        & $t 'src/guilda-core/guilda_core/__init__.py' '(?m)^__version__ = "(?<v>[^"]+)"' 'Pep440'
        & $t 'src/guilda-cli/pyproject.toml' '(?m)^version = "(?<v>[^"]+)"' 'Pep440'
        & $t 'src/guilda-cli/pyproject.toml' 'guilda-core==(?<v>[0-9][0-9A-Za-z.]*)' 'Pep440'
        & $t 'src/guilda-mcp/pyproject.toml' '(?m)^version = "(?<v>[^"]+)"' 'Pep440'
        & $t 'src/guilda-mcp/pyproject.toml' 'guilda-core==(?<v>[0-9][0-9A-Za-z.]*)' 'Pep440'
        & $t 'src/guilda-mcp/guilda_mcp/__init__.py' '(?m)^__version__ = "(?<v>[^"]+)"' 'Pep440'
        & $t 'src/guilda-ui/tauri/Cargo.toml' '(?m)^version = "(?<v>[^"]+)"' 'SemVer'
        & $t 'src/guilda-ui/tauri/Cargo.lock' '(?m)^name = "guilda-(chat|ui-client)"\r?\nversion = "(?<v>[^"]+)"' 'SemVer' 2
        & $t 'src/guilda-ui/tauri/app/src-tauri/tauri.conf.json' '(?m)^  "version": "(?<v>[^"]+)"' 'SemVer'
        & $t 'src/guilda-ui/tauri/app/package.json' '(?m)^  "version": "(?<v>[^"]+)"' 'SemVer'
        & $t 'src/guilda-ui/tauri/app/package-lock.json' '(?m)\A\{\r?\n  "name": "guilda-chat",\r?\n  "version": "(?<v>[^"]+)"' 'SemVer'
        & $t 'src/guilda-ui/tauri/app/package-lock.json' '(?m)^    "": \{\r?\n      "name": "guilda-chat",\r?\n      "version": "(?<v>[^"]+)"' 'SemVer'
        & $t 'src/guilda-ui/explorer/Cargo.toml' '(?m)^version = "(?<v>[^"]+)"' 'SemVer'
        & $t 'src/guilda-ui/explorer/Cargo.lock' '(?m)^name = "guilda-explorer"\r?\nversion = "(?<v>[^"]+)"' 'SemVer'
        & $t 'src/guilda-ui/winui/Directory.Build.props' '<Version>(?<v>[^<]+)</Version>' 'SemVer'
        & $t 'src/guilda-privsvc/Directory.Build.props' '<Version>(?<v>[^<]+)</Version>' 'SemVer'
        & $t 'src/guilda-pwsh/GuildaAI/GuildaAI.psd1' "(?m)^\s*ModuleVersion\s*=\s*'(?<v>[^']+)'" 'Module'
        & $t 'src/guilda-pwsh/GuildaAI/GuildaAI.psd1' "(?m)^\s*Prerelease\s*=\s*'(?<v>[^']*)'" 'Label'
    )
}

function Get-GuildaReleaseVersion {
    <# .SYNOPSIS The release version from the VERSION file. #>
    [OutputType([string])]
    param([string]$Root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path)
    $file = Join-Path $Root 'VERSION'
    if (-not (Test-Path -LiteralPath $file)) { throw "No VERSION file in $Root." }
    $v = (Get-Content -Raw -LiteralPath $file).Trim()
    if (-not (Test-GuildaReleaseVersion $v)) { throw "VERSION holds '$v', which is not a release version (e.g. 1.0.0-rc.1)." }
    $v
}

function Test-GuildaVersionConsistency {
    <#
    .SYNOPSIS
        Lists every version target that does not carry the VERSION file's version (empty when all agree).
    #>
    [OutputType([object[]])]
    param([string]$Root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path)
    $version = Get-GuildaReleaseVersion -Root $Root
    foreach ($target in Get-GuildaVersionTarget) {
        $path = Join-Path $Root $target.Path
        $expected = ConvertTo-GuildaVersionFormat -Version $version -Format $target.Format
        $found = @([regex]::Matches((Get-Content -Raw -LiteralPath $path), $target.Pattern) | ForEach-Object { $_.Groups['v'].Value })
        if ($found.Count -ne $target.Count) {
            [pscustomobject]@{ Path = $target.Path; Expected = $expected; Found = "$($found.Count) match(es), expected $($target.Count)" }
        } elseif (@($found | Where-Object { $_ -cne $expected }).Count -gt 0) {
            [pscustomobject]@{ Path = $target.Path; Expected = $expected; Found = ($found -join ', ') }
        }
    }
}

function Set-GuildaVersion {
    <#
    .SYNOPSIS
        Writes a new release version to VERSION and to every component.
    .EXAMPLE
        Set-GuildaVersion -Version 1.0.0-rc.2 -WhatIf
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$Version,
        [string]$Root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
    )
    if (-not (Test-GuildaReleaseVersion $Version)) { throw "Not a GuildaOS release version: '$Version' (expected e.g. 1.0.0 or 1.0.0-rc.1)." }
    # Check every target first, so a drifted file stops the change before anything is written.
    $plan = foreach ($target in Get-GuildaVersionTarget) {
        $path = Join-Path $Root $target.Path
        $text = Get-Content -Raw -LiteralPath $path
        $count = [regex]::Matches($text, $target.Pattern).Count
        if ($count -ne $target.Count) { throw "$($target.Path): the version pattern matched $count time(s), expected $($target.Count). Fix Get-GuildaVersionTarget." }
        [pscustomobject]@{ Target = $target; Path = $path; New = (ConvertTo-GuildaVersionFormat -Version $Version -Format $target.Format) }
    }
    foreach ($group in $plan | Group-Object Path) {
        $text = Get-Content -Raw -LiteralPath $group.Name
        foreach ($p in $group.Group) {
            $new = $p.New
            $text = [regex]::Replace($text, $p.Target.Pattern, {
                    param($m)
                    $g = $m.Groups['v']
                    $m.Value.Substring(0, $g.Index - $m.Index) + $new + $m.Value.Substring($g.Index - $m.Index + $g.Length)
                })
        }
        if ($PSCmdlet.ShouldProcess($group.Name, "Set version $Version")) {
            [IO.File]::WriteAllText($group.Name, $text, [Text.UTF8Encoding]::new($false))
        }
    }
    if ($PSCmdlet.ShouldProcess((Join-Path $Root 'VERSION'), "Set version $Version")) {
        [IO.File]::WriteAllText((Join-Path $Root 'VERSION'), "$Version`n", [Text.UTF8Encoding]::new($false))
    }
}

function Get-GuildaChangelogSection {
    <#
    .SYNOPSIS
        The CHANGELOG.md section of one version (the text under '## [<version>]' up to the next '## ').
    #>
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Version,
        [string]$Path = (Join-Path $PSScriptRoot '../../CHANGELOG.md')
    )
    $lines = Get-Content -LiteralPath $Path
    $start = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match "^## \[$([regex]::Escape($Version))\]") { $start = $i; break }
    }
    if ($start -lt 0) { throw "CHANGELOG.md has no section for $Version ('## [$Version] - YYYY-MM-DD')." }
    $end = $lines.Count
    for ($i = $start + 1; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^## ') { $end = $i; break }
    }
    ($lines[$start..($end - 1)] -join "`n").Trim()
}

function Get-GuildaBundleLayout {
    <#
    .SYNOPSIS
        What goes into the release bundle: repository paths (Source) and folders CI built (Component).
    .DESCRIPTION
        Components: PrivSvc (dotnet publish), Shell (the WinUI shell, self-contained), Chat (the Tauri
        window, one exe) and Wheelhouse (wheels of guilda-core/cli/mcp and their dependencies, built for the
        Python the installer uses, with python-version.txt). The layer is copied from the repository as it
        is. The Explorer menu is not in the bundle until releases are signed (ADR-0019).
    #>
    [OutputType([object[]])]
    param()
    $s = { param($From, $To) [pscustomobject]@{ Kind = 'Source'; From = $From; To = $To } }
    $c = { param($From, $To) [pscustomobject]@{ Kind = 'Component'; From = $From; To = $To } }
    @(
        & $s 'provisioning' 'layer/provisioning'
        & $s 'builder' 'layer/builder'
        & $s 'tools/common' 'layer/tools/common'
        & $s 'PSScriptAnalyzerSettings.psd1' 'layer/PSScriptAnalyzerSettings.psd1'
        & $s 'src/guilda-pwsh/GuildaAI' 'modules/GuildaAI'
        & $s 'tools/release/Guilda.Bundle.psm1' 'Guilda.Bundle.psm1'
        & $s 'tools/release/Install-GuildaOS.ps1' 'Install-GuildaOS.ps1'
        & $s 'tools/release/Update-GuildaOS.ps1' 'Update-GuildaOS.ps1'
        & $s 'LICENSES' 'LICENSES'
        & $s 'LICENSING.md' 'LICENSING.md'
        & $s 'CHANGELOG.md' 'CHANGELOG.md'
        & $c 'PrivSvc' 'privsvc'
        & $c 'Shell' 'shell'
        & $c 'Chat' 'chat'
        & $c 'Wheelhouse' 'wheelhouse'
    )
}

function New-GuildaReleaseStage {
    <#
    .SYNOPSIS
        Copies the layer and the built components into OutputDirectory\GuildaOS-<version>-win-x64.
    .DESCRIPTION
        First step of a release. CI signs the staged folder after this step, and only then
        Complete-GuildaReleaseBundle writes manifest.json and zips it: the manifest must hash the signed files.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][hashtable]$ComponentPath,
        [Parameter(Mandatory)][string]$OutputDirectory,
        [string]$Root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
    )
    $version = Get-GuildaReleaseVersion -Root $Root
    $drift = @(Test-GuildaVersionConsistency -Root $Root)
    if ($drift.Count) { throw "Component versions differ from VERSION ($version):`n$(($drift | ForEach-Object { " - $($_.Path): $($_.Found)" }) -join "`n")" }
    $null = Get-GuildaChangelogSection -Version $version -Path (Join-Path $Root 'CHANGELOG.md')
    $stage = Join-Path $OutputDirectory "GuildaOS-$version-win-x64"
    if (-not $PSCmdlet.ShouldProcess($stage, 'Stage the release bundle')) { return }

    $null = New-Item -ItemType Directory -Path $OutputDirectory -Force
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
    $null = New-Item -ItemType Directory -Path $stage
    $components = [Collections.Generic.List[string]]::new()
    foreach ($item in Get-GuildaBundleLayout) {
        $from = if ($item.Kind -eq 'Source') { Join-Path $Root $item.From } else { $ComponentPath[$item.From] }
        if (-not $from) { throw "Component '$($item.From)' was not given (ComponentPath.$($item.From))." }
        if (-not (Test-Path -LiteralPath $from)) { throw "$($item.Kind) '$($item.From)' not found at $from." }
        if ($item.Kind -eq 'Component') { $components.Add($item.From) }
        $to = Join-Path $stage $item.To
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $to) -Force
        if (Test-Path -LiteralPath $from -PathType Container) {
            Copy-Item -LiteralPath $from -Destination $to -Recurse -Force
        } else {
            Copy-Item -LiteralPath $from -Destination $to -Force
        }
    }
    # Build leftovers never ship: caches, debug symbols, test output.
    Get-ChildItem -LiteralPath $stage -Recurse -Force |
        Where-Object { $_.Name -in '__pycache__', '.pytest_cache', '.mypy_cache', '.ruff_cache', 'TestResults' -or $_.Extension -in '.pdb', '.pyc' } |
        Sort-Object { $_.FullName.Length } -Descending | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
    [pscustomobject]@{ Folder = $stage; Version = $version; Components = @($components) }
}

function Complete-GuildaReleaseBundle {
    <#
    .SYNOPSIS
        Writes manifest.json for a staged (and, if -Signed, signed) folder, zips it and writes SHA256SUMS.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Stage,
        [string]$GitCommit = '',
        [switch]$Signed
    )
    $name = Split-Path -Leaf $Stage.Folder
    $out = Split-Path -Parent $Stage.Folder
    $zip = Join-Path $out "$name.zip"
    if (-not $PSCmdlet.ShouldProcess($zip, 'Write manifest.json, the zip and SHA256SUMS')) { return }
    $manifest = [ordered]@{
        schemaVersion = 1; name = 'GuildaOS'; version = $Stage.Version; gitCommit = $GitCommit
        createdUtc = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'); signed = [bool]$Signed
        components = @($Stage.Components); files = @(Get-GuildaBundleFileHash -Path $Stage.Folder)
    }
    $manifest | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $Stage.Folder 'manifest.json') -Encoding utf8NoBOM
    if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip -Force }
    [IO.Compression.ZipFile]::CreateFromDirectory($Stage.Folder, $zip, [IO.Compression.CompressionLevel]::Optimal, $true)
    $sha = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
    "$sha  $name.zip" | Set-Content -LiteralPath (Join-Path $out 'SHA256SUMS') -Encoding utf8NoBOM
    [pscustomobject]@{ Zip = $zip; Sha256 = $sha; Folder = $Stage.Folder; Version = $Stage.Version; Manifest = [pscustomobject]$manifest }
}

function New-GuildaReleaseBundle {
    <#
    .SYNOPSIS
        Stages and completes a bundle in one step (no signing in between): the zip, SHA256SUMS and manifest.
    .EXAMPLE
        New-GuildaReleaseBundle -ComponentPath @{ PrivSvc = 'out/privsvc'; Shell = 'out/shell'; Chat = 'out/chat'; Wheelhouse = 'out/wheelhouse' } -OutputDirectory out/release
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][hashtable]$ComponentPath,
        [Parameter(Mandatory)][string]$OutputDirectory,
        [string]$Root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path,
        [string]$GitCommit = '',
        [switch]$Signed
    )
    $stage = New-GuildaReleaseStage -ComponentPath $ComponentPath -OutputDirectory $OutputDirectory -Root $Root
    if ($stage) { Complete-GuildaReleaseBundle -Stage $stage -GitCommit $GitCommit -Signed:$Signed }
}

Export-ModuleMember -Function Test-GuildaReleaseVersion, ConvertTo-GuildaVersionFormat, Get-GuildaVersionTarget, Get-GuildaReleaseVersion,
    Test-GuildaVersionConsistency, Set-GuildaVersion, Get-GuildaChangelogSection, Get-GuildaBundleLayout, New-GuildaReleaseStage,
    Complete-GuildaReleaseBundle, New-GuildaReleaseBundle
