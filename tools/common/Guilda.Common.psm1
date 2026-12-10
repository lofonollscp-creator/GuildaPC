# SPDX-License-Identifier: Apache-2.0
# Shared helpers for GuildaOS PowerShell tooling: structured logging, privilege checks
# and verification of official ISO hashes.

#Requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:LevelOrder = @{ Debug = 0; Info = 1; Warning = 2; Error = 3 }

function Get-GuildaLogDirectory {
    <#
    .SYNOPSIS
        Returns the directory where GuildaOS tooling writes its JSON-lines logs.
    .DESCRIPTION
        Honours $env:GUILDA_LOG_DIR. Defaults to %ProgramData%\GuildaOS\logs on Windows when
        elevated, %LOCALAPPDATA%\GuildaOS\logs otherwise, and $XDG_STATE_HOME/guildaos/logs on Linux.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    if ($env:GUILDA_LOG_DIR) { return $env:GUILDA_LOG_DIR }
    if ($IsWindows) {
        if (Test-GuildaIsAdministrator) { return (Join-Path $env:ProgramData 'GuildaOS\logs') }
        return (Join-Path $env:LOCALAPPDATA 'GuildaOS\logs')
    }
    $stateHome = if ($env:XDG_STATE_HOME) { $env:XDG_STATE_HOME } else { Join-Path $HOME '.local/state' }
    return (Join-Path $stateHome 'guildaos/logs')
}

function Write-GuildaLog {
    <#
    .SYNOPSIS
        Writes a structured log entry to the console streams and to a JSON-lines file.
    .PARAMETER Message
        Human-readable message.
    .PARAMETER Level
        Debug, Info, Warning or Error. Error entries are logged, not thrown.
    .PARAMETER Component
        Logical component name; also selects the log file (<component>.log).
    .PARAMETER Data
        Optional hashtable of structured fields.
    .PARAMETER NoConsole
        Only write to the log file (for per-item audit entries already summarised on screen).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)][string]$Message,
        [ValidateSet('Debug', 'Info', 'Warning', 'Error')][string]$Level = 'Info',
        [ValidatePattern('^[a-z0-9][a-z0-9._-]{0,63}$')][string]$Component = 'guilda',
        [hashtable]$Data,
        [switch]$NoConsole
    )

    $minLevel = if ($env:GUILDA_LOG_LEVEL -and $script:LevelOrder.ContainsKey($env:GUILDA_LOG_LEVEL)) {
        $env:GUILDA_LOG_LEVEL
    } else { 'Info' }

    $entry = [ordered]@{
        ts        = (Get-Date).ToUniversalTime().ToString('o')
        level     = $Level
        component = $Component
        message   = $Message
    }
    if ($Data) { $entry.data = $Data }

    $line = "[$Component] $Message"
    if (-not $NoConsole) { switch ($Level) {
        'Debug' { Write-Debug $line }
        'Info' { Write-Information $line -InformationAction Continue }
        'Warning' { Write-Warning $line }
        'Error' { Write-Information "ERROR: $line" -InformationAction Continue }
    } }

    if ($script:LevelOrder[$Level] -lt $script:LevelOrder[$minLevel]) { return }
    try {
        $dir = Get-GuildaLogDirectory
        if (-not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Path $dir -Force }
        $json = $entry | ConvertTo-Json -Compress -Depth 6
        Add-Content -LiteralPath (Join-Path $dir "$Component.log") -Value $json -Encoding utf8
    } catch {
        # Logging must never break the caller.
        Write-Warning "[guilda-log] could not write log file: $($_.Exception.Message)"
    }
}

function Test-GuildaIsAdministrator {
    <#
    .SYNOPSIS
        True when the current process runs elevated (Windows) or as root (Unix).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    if ($IsWindows) {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = [Security.Principal.WindowsPrincipal]::new($identity)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    }
    return ((& id -u) -eq '0')
}

function Test-GuildaSha256Format {
    <#
    .SYNOPSIS
        True when the string is a 64-character hexadecimal SHA-256 digest.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Value)

    return ($Value -match '^[0-9a-fA-F]{64}$')
}

function Get-GuildaIsoManifest {
    <#
    .SYNOPSIS
        Loads and validates builder/manifests/iso-hashes.json.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "ISO manifest not found: $Path"
    }
    $manifest = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    if ($manifest.schemaVersion -ne 1) {
        throw "Unsupported ISO manifest schemaVersion '$($manifest.schemaVersion)' in $Path (expected 1)."
    }
    foreach ($iso in @($manifest.isos)) {
        foreach ($field in 'name', 'edition', 'version', 'language', 'arch', 'sha256', 'source') {
            if (-not ($iso.PSObject.Properties.Name -contains $field) -or [string]::IsNullOrWhiteSpace($iso.$field)) {
                throw "ISO manifest entry is missing '$field': $($iso | ConvertTo-Json -Compress)"
            }
        }
        if (-not (Test-GuildaSha256Format -Value $iso.sha256)) {
            throw "ISO manifest entry '$($iso.name)' has an invalid sha256."
        }
    }
    return $manifest
}

function Assert-GuildaIsoHash {
    <#
    .SYNOPSIS
        Verifies an ISO against an expected SHA-256 or the official-hash manifest.
    .DESCRIPTION
        Computes the SHA-256 of -Path and compares it with -ExpectedSha256 when given; otherwise the
        digest must appear in the manifest. Throws on mismatch. With -SkipHashCheck the check is
        skipped and a warning is logged (for experiments only).
        Returns an object with Path, Sha256, Verified and ManifestEntry.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$ExpectedSha256,
        [string]$ManifestPath,
        [switch]$SkipHashCheck,
        [string]$Component = 'guilda'
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "ISO not found: $Path" }
    $resolved = (Resolve-Path -LiteralPath $Path).ProviderPath

    if ($SkipHashCheck) {
        Write-GuildaLog -Level Warning -Component $Component -Message "ISO hash check SKIPPED for $resolved. Do not promote anything built from it to a physical PC." -Data @{ iso = $resolved }
        return [pscustomobject]@{ Path = $resolved; Sha256 = $null; Verified = $false; ManifestEntry = $null }
    }

    if ($ExpectedSha256 -and -not (Test-GuildaSha256Format -Value $ExpectedSha256)) {
        throw "ExpectedSha256 is not a valid SHA-256 digest."
    }
    if (-not $ExpectedSha256 -and -not $ManifestPath) {
        throw 'Provide -ExpectedSha256 (from the Microsoft download page) or -ManifestPath, or -SkipHashCheck.'
    }

    Write-GuildaLog -Component $Component -Message "Computing SHA-256 of $resolved (this can take a minute)..."
    $actual = (Get-FileHash -LiteralPath $resolved -Algorithm SHA256).Hash.ToLowerInvariant()

    $entry = $null
    if ($ManifestPath -and (Test-Path -LiteralPath $ManifestPath)) {
        $manifest = Get-GuildaIsoManifest -Path $ManifestPath
        $entry = @($manifest.isos) | Where-Object { $_.sha256.ToLowerInvariant() -eq $actual } | Select-Object -First 1
    }

    if ($ExpectedSha256) {
        if ($actual -ne $ExpectedSha256.ToLowerInvariant()) {
            Write-GuildaLog -Level Error -Component $Component -Message 'ISO hash mismatch.' -Data @{ iso = $resolved; expected = $ExpectedSha256.ToLowerInvariant(); actual = $actual }
            throw "ISO hash mismatch for $resolved. Expected $($ExpectedSha256.ToLowerInvariant()), got $actual. Re-download the ISO from Microsoft."
        }
    } elseif (-not $entry) {
        Write-GuildaLog -Level Error -Component $Component -Message 'ISO hash not in manifest.' -Data @{ iso = $resolved; actual = $actual }
        throw "SHA-256 $actual of $resolved is not listed in $ManifestPath. Add the official hash from Microsoft's download page, or pass -ExpectedSha256."
    }

    Write-GuildaLog -Component $Component -Message "ISO hash verified: $actual" -Data @{ iso = $resolved; sha256 = $actual; manifestEntry = if ($entry) { $entry.name } else { $null } }
    return [pscustomobject]@{ Path = $resolved; Sha256 = $actual; Verified = $true; ManifestEntry = $entry }
}

Export-ModuleMember -Function Get-GuildaLogDirectory, Write-GuildaLog, Test-GuildaIsAdministrator,
    Test-GuildaSha256Format, Get-GuildaIsoManifest, Assert-GuildaIsoHash
