# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
    winget for GuildaPrivSvc, through the Microsoft.WinGet.Client module (the winget CLI is not supported
    as SYSTEM; the module is, for machine-wide packages).
.DESCRIPTION
    Called by the service with an argument list (values already validated). Prints one JSON line:
    {"ok": bool, "installed_version": string|null, "status": string, "detail": string}.
#>
#Requires -Version 7.4
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Get', 'Install', 'Uninstall')][string]$Action,
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9][A-Za-z0-9_\-+]*(\.[A-Za-z0-9_\-+]+)+$')][string]$Id,
    [ValidatePattern('^[0-9A-Za-z][0-9A-Za-z.\-+_]{0,63}$')][string]$Version
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

function Write-Result([bool]$Ok, [string]$Status, [string]$Detail = '', [string]$Installed = $null) {
    [ordered]@{ ok = $Ok; installed_version = $Installed; status = $Status; detail = $Detail } |
        ConvertTo-Json -Compress
}

function Get-Installed {
    $found = @(Get-WinGetPackage -Id $Id -MatchOption Equals | Where-Object { $_.Id -eq $Id })
    if ($found.Count -eq 0) { return $null }
    [string]$found[0].InstalledVersion
}

try {
    if (-not (Get-Command Install-WinGetPackage -ErrorAction SilentlyContinue)) {
        Import-Module Microsoft.WinGet.Client
    }
    switch ($Action) {
        'Get' {
            $installed = Get-Installed
            Write-Result -Ok $true -Status 'Ok' -Installed $installed
        }
        'Install' {
            $options = @{ Id = $Id; MatchOption = 'Equals'; Source = 'winget'; Mode = 'Silent'; Scope = 'SystemOrUnknown' }
            if ($Version) { $options.Version = $Version }
            $result = Install-WinGetPackage @options
            Write-Result -Ok ([string]$result.Status -eq 'Ok') -Status ([string]$result.Status) `
                -Detail "installer exit $($result.InstallerErrorCode), extended $($result.ExtendedErrorCode)" -Installed (Get-Installed)
        }
        'Uninstall' {
            $result = Uninstall-WinGetPackage -Id $Id -MatchOption Equals -Source winget -Mode Silent
            Write-Result -Ok ([string]$result.Status -eq 'Ok') -Status ([string]$result.Status) `
                -Detail "uninstaller exit $($result.UninstallerErrorCode), extended $($result.ExtendedErrorCode)" -Installed (Get-Installed)
        }
    }
} catch {
    Write-Result -Ok $false -Status 'Error' -Detail $_.Exception.Message
}
