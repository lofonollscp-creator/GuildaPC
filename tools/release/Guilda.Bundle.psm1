# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
    The GuildaOS release bundle from the inside (W10, ADR-0019): file hashes, the manifest check, the
    signature check, the component list and the small decisions Install-GuildaOS.ps1 makes.
.DESCRIPTION
    This module travels in the bundle next to Install-GuildaOS.ps1, so it must not depend on the
    repository. Everything here that does not touch the system is a plain function, tested on any OS.
#>
#Requires -Version 7.4
Set-StrictMode -Version Latest

# Files that can carry an Authenticode signature and that a signed release must have signed.
$script:SignableExtensions = '.exe', '.dll', '.ps1', '.psm1', '.psd1'

function Get-GuildaBundleFileHash {
    <#
    .SYNOPSIS
        Every file under a folder (except manifest.json at its root): relative path with '/', size and
        SHA-256, sorted by path (ordinal).
    #>
    [OutputType([object[]])]
    param([Parameter(Mandatory)][string]$Path)
    $root = (Resolve-Path -LiteralPath $Path).ProviderPath.TrimEnd([IO.Path]::DirectorySeparatorChar, '/')
    $items = foreach ($f in Get-ChildItem -LiteralPath $root -Recurse -File -Force) {
        $rel = $f.FullName.Substring($root.Length + 1).Replace('\', '/')
        if ($rel -eq 'manifest.json') { continue }
        [ordered]@{ path = $rel; size = $f.Length; sha256 = (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash.ToLowerInvariant() }
    }
    @($items | Sort-Object { $_.path } -Culture '' -CaseSensitive)
}

function Test-GuildaBundle {
    <#
    .SYNOPSIS
        Checks an unpacked bundle against its manifest.json. Returns the manifest and the problems found;
        a bundle is usable only when Problems is empty.
    .DESCRIPTION
        Every listed file must exist with the same size and SHA-256, and no other file may be there: an
        extra file is as suspicious as a changed one. Links are refused.
    #>
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Path)
    $problems = [Collections.Generic.List[string]]::new()
    $manifest = $null
    $manifestPath = Join-Path $Path 'manifest.json'
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
        $problems.Add('manifest.json is missing.')
        return [pscustomobject]@{ Ok = $false; Manifest = $null; Problems = @($problems) }
    }
    try { $manifest = Get-Content -Raw -LiteralPath $manifestPath | ConvertFrom-Json -AsHashtable } catch {
        $problems.Add("manifest.json is not valid JSON: $($_.Exception.Message)")
        return [pscustomobject]@{ Ok = $false; Manifest = $null; Problems = @($problems) }
    }
    foreach ($key in 'schemaVersion', 'name', 'version', 'signed', 'components', 'files') {
        if (-not $manifest.ContainsKey($key)) { $problems.Add("manifest.json has no '$key'.") }
    }
    if ($problems.Count) { return [pscustomobject]@{ Ok = $false; Manifest = $manifest; Problems = @($problems) } }
    if ($manifest.schemaVersion -ne 1 -or $manifest.name -ne 'GuildaOS') { $problems.Add('manifest.json is not a GuildaOS bundle manifest (schemaVersion 1).') }

    $links = @(Get-ChildItem -LiteralPath $Path -Recurse -Force | Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint })
    foreach ($l in $links) { $problems.Add("Link in the bundle: $($l.FullName)") }

    $listed = @{}
    foreach ($f in @($manifest.files)) {
        $rel = [string]$f.path
        if ($rel -notmatch '^[A-Za-z0-9 _.()+@-]+(/[A-Za-z0-9 _.()+@-]+)*$' -or $rel -match '(^|/)\.\.?(/|$)') {
            $problems.Add("Bad path in manifest.json: '$rel'"); continue
        }
        $listed[$rel] = $f
    }
    $actual = @{}
    foreach ($f in Get-GuildaBundleFileHash -Path $Path) { $actual[$f.path] = $f }
    foreach ($rel in $listed.Keys | Sort-Object) {
        if (-not $actual.ContainsKey($rel)) { $problems.Add("Missing: $rel"); continue }
        if ($actual[$rel].sha256 -ne $listed[$rel].sha256 -or $actual[$rel].size -ne $listed[$rel].size) { $problems.Add("Changed: $rel") }
    }
    foreach ($rel in $actual.Keys | Sort-Object) {
        if (-not $listed.ContainsKey($rel)) { $problems.Add("Not in manifest.json: $rel") }
    }
    [pscustomobject]@{ Ok = ($problems.Count -eq 0); Manifest = $manifest; Problems = @($problems) }
}

function Get-GuildaSignableFile {
    <# .SYNOPSIS The files of a bundle a signed release must carry a valid Authenticode signature on. #>
    [OutputType([string[]])]
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string[]]$Component)
    $folders = @{ PrivSvc = 'privsvc'; Shell = 'shell'; Chat = 'chat' }
    # Our own code only: third-party DLLs keep their publishers' signatures, or none.
    $own = '^(Guilda|guilda|GuildaShell|GuildaPrivSvc)'
    $files = foreach ($c in $Component) {
        if (-not $folders.ContainsKey($c)) { continue }
        Get-ChildItem -LiteralPath (Join-Path $Path $folders[$c]) -Recurse -File |
            Where-Object { $_.Extension -in '.exe', '.dll' -and $_.Name -match $own }
    }
    $scripts = Get-ChildItem -LiteralPath $Path -Recurse -File | Where-Object { $_.Extension -in '.ps1', '.psm1' }
    @(@($files) + @($scripts) | ForEach-Object { $_.FullName } | Sort-Object -Unique)
}

function Test-GuildaBundleSignature {
    <#
    .SYNOPSIS
        For a signed release: every signable file is validly signed, and all by the same subject.
    .PARAMETER GetSignature
        For tests: a scriptblock taking a path and returning an object with Status and SignerCertificate.Subject.
    #>
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string[]]$Component,
        [scriptblock]$GetSignature = { param($File) Get-AuthenticodeSignature -LiteralPath $File }
    )
    $problems = [Collections.Generic.List[string]]::new()
    $subjects = [Collections.Generic.HashSet[string]]::new()
    foreach ($file in Get-GuildaSignableFile -Path $Path -Component $Component) {
        $sig = & $GetSignature $file
        if ("$($sig.Status)" -ne 'Valid') { $problems.Add("Not validly signed ($($sig.Status)): $file"); continue }
        $null = $subjects.Add($sig.SignerCertificate.Subject)
    }
    if ($subjects.Count -gt 1) { $problems.Add("Signed by more than one subject: $(@($subjects) -join ' | ')") }
    [pscustomobject]@{ Ok = ($problems.Count -eq 0); Subject = @($subjects) | Select-Object -First 1; Problems = @($problems) }
}

function Get-GuildaInstallComponent {
    <#
    .SYNOPSIS
        The parts Install-GuildaOS.ps1 can install, what each needs, and which are installed by default.
    #>
    [OutputType([object[]])]
    param()
    $c = { param($Name, $Requires, $Default, $Description) [pscustomobject]@{ Name = $Name; Requires = @($Requires); Default = $Default; Description = $Description } }
    @(
        & $c 'Layer' @() $true 'Provisioning engine, profiles, builder and local package checker in %ProgramFiles%\GuildaOS'
        & $c 'Runtime' @('Layer') $true 'The assistant (guilda-core, guilda, guilda-mcp) in its own Python environment'
        & $c 'PrivSvc' @('Layer') $true 'GuildaPrivSvc, the privileged service for approved system changes'
        & $c 'Shell' @('Runtime') $true 'The tray, Ctrl+Alt+Space and the WinUI chat window'
        & $c 'Terminal' @('Runtime') $true 'The GuildaAI PowerShell module (Ctrl+G) for all users'
        & $c 'Chat' @('Runtime') $false 'The Tauri chat window'
        & $c 'ClaudeCode' @('Runtime') $false 'GuildaOS tools and skills for Claude Code (system scope)'
    )
}

function Resolve-GuildaInstallComponent {
    <#
    .SYNOPSIS
        The components to install, in install order, with everything they need. No request = the defaults.
    #>
    [OutputType([string[]])]
    param([string[]]$Requested = @())
    $all = Get-GuildaInstallComponent
    $byName = @{}
    foreach ($c in $all) { $byName[$c.Name] = $c }
    $wanted = if ($Requested.Count) { $Requested } else { @($all | Where-Object Default | ForEach-Object Name) }
    $chosen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $queue = [Collections.Generic.Queue[string]]::new()
    foreach ($w in $wanted) {
        if (-not $byName.ContainsKey($w)) { throw "Unknown component '$w'. Known: $(($all.Name) -join ', ')." }
        $queue.Enqueue($byName[$w].Name)
    }
    while ($queue.Count) {
        $n = $queue.Dequeue()
        if ($chosen.Add($n)) { foreach ($r in $byName[$n].Requires) { $queue.Enqueue($r) } }
    }
    # Install order is the declaration order, which puts what is needed first.
    @($all | Where-Object { $chosen.Contains($_.Name) } | ForEach-Object Name)
}

function Get-GuildaPathValue {
    <#
    .SYNOPSIS
        A PATH value with one folder added at the end, or removed (compared without case or trailing '\').
    #>
    [OutputType([string])]
    param([AllowEmptyString()][string]$Current, [Parameter(Mandatory)][string]$Folder, [switch]$Remove)
    $norm = { param($p) $p.Trim().TrimEnd('\').ToLowerInvariant() }
    $target = & $norm $Folder
    $parts = @($Current -split ';' | Where-Object { $_.Trim() } | Where-Object { (& $norm $_) -ne $target })
    if (-not $Remove) { $parts += $Folder }
    $parts -join ';'
}

function Test-GuildaWheelhousePython {
    <#
    .SYNOPSIS
        True when the Python found (e.g. '3.14.2') has the MAJOR.MINOR the wheelhouse was built for
        (wheelhouse/python-version.txt, e.g. '3.14').
    #>
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Wheelhouse, [Parameter(Mandatory)][string]$PythonVersion)
    $file = Join-Path $Wheelhouse 'python-version.txt'
    if (-not (Test-Path -LiteralPath $file)) { throw "The wheelhouse has no python-version.txt: $Wheelhouse" }
    $wanted = (Get-Content -Raw -LiteralPath $file).Trim()
    if ($wanted -notmatch '^\d+\.\d+$') { throw "python-version.txt holds '$wanted', expected MAJOR.MINOR." }
    $have = ($PythonVersion.Trim() -split '\.')[0..1] -join '.'
    $have -eq $wanted
}

function ConvertTo-GuildaVersionKey {
    <#
    .SYNOPSIS
        A sortable key for a GuildaOS version (MAJOR.MINOR.PATCH[-alpha|beta|rc.N]); a release sorts after
        its pre-releases.
    #>
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Version)
    $m = [regex]::Match($Version, '^(\d{1,4})\.(\d{1,4})\.(\d{1,5})(?:-(alpha|beta|rc)\.([1-9]\d{0,2}))?$')
    if (-not $m.Success) { throw "Not a GuildaOS version: '$Version'." }
    $stage = if ($m.Groups[4].Success) { @{ alpha = 1; beta = 2; rc = 3 }[$m.Groups[4].Value] } else { 9 }
    $n = if ($m.Groups[5].Success) { [int]$m.Groups[5].Value } else { 0 }
    '{0:D4}.{1:D4}.{2:D5}.{3}.{4:D3}' -f [int]$m.Groups[1].Value, [int]$m.Groups[2].Value, [int]$m.Groups[3].Value, $stage, $n
}

function Test-GuildaUpgradePath {
    <#
    .SYNOPSIS
        May this bundle replace what is installed? Refuses a downgrade (unless allowed), an unsigned
        release over a signed one, and a release signed by a different publisher.
    .PARAMETER Installed
        install.json of the current installation, or $null for a first install.
    .PARAMETER Subject
        The signer of the new bundle (Test-GuildaBundleSignature), or $null when it is unsigned.
    #>
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][object]$Installed,
        [Parameter(Mandatory)][string]$Version,
        [AllowNull()][AllowEmptyString()][string]$Subject,
        [switch]$AllowDowngrade
    )
    $problems = [Collections.Generic.List[string]]::new()
    if ($null -ne $Installed) {
        $old = "$($Installed.version)"
        if (-not $AllowDowngrade -and (ConvertTo-GuildaVersionKey $Version) -lt (ConvertTo-GuildaVersionKey $old)) {
            $problems.Add("GuildaOS $old is installed; $Version is older (use -AllowDowngrade if you mean it).")
        }
        $wasSigned = $Installed.PSObject.Properties['signed'] -and [bool]$Installed.signed
        $oldSubject = if ($Installed.PSObject.Properties['publisher']) { "$($Installed.publisher)" } else { '' }
        if ($wasSigned -and -not $Subject) {
            $problems.Add('The installed release is code-signed and this one is not: refusing to replace it.')
        } elseif ($oldSubject -and $Subject -and $Subject -cne $oldSubject) {
            $problems.Add("The installed release was signed by '$oldSubject', this one by '$Subject'.")
        }
    }
    [pscustomobject]@{ Ok = ($problems.Count -eq 0); Problems = @($problems) }
}

function Get-GuildaWheelhousePython {
    <# .SYNOPSIS The MAJOR.MINOR of Python the wheelhouse was built for. #>
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Wheelhouse)
    (Get-Content -Raw -LiteralPath (Join-Path $Wheelhouse 'python-version.txt')).Trim()
}

Export-ModuleMember -Function Get-GuildaBundleFileHash, Test-GuildaBundle, Get-GuildaSignableFile, Test-GuildaBundleSignature,
    Get-GuildaInstallComponent, Resolve-GuildaInstallComponent, Get-GuildaPathValue, Test-GuildaWheelhousePython, Get-GuildaWheelhousePython,
    ConvertTo-GuildaVersionKey, Test-GuildaUpgradePath
