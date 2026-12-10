# SPDX-License-Identifier: GPL-3.0-or-later
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.6.0' }
# Invoke-GuildaWinget.ps1 with the Microsoft.WinGet.Client cmdlets replaced by stubs.

BeforeAll {
    $script:Helper = (Resolve-Path (Join-Path $PSScriptRoot '../../../src/guilda-privsvc/src/Guilda.PrivSvc/Invoke-GuildaWinget.ps1')).Path
    # Shared with the stubs, which run in the global scope like the real module's cmdlets.
    $script:Fake = @{ Installed = @{}; Calls = [System.Collections.Generic.List[string]]::new() }
    Set-Variable -Name GuildaWingetFake -Value $Fake -Scope Global
    $script:Stubs = @{
        'Get-WinGetPackage'       = {
            param([string]$Id, [string]$MatchOption)
            if ($MatchOption -ne 'Equals') { throw "expected an exact match, got '$MatchOption'" }
            $f = Get-Variable -Name GuildaWingetFake -Scope Global -ValueOnly
            if ($f.Installed.ContainsKey($Id)) { [pscustomobject]@{ Id = $Id; InstalledVersion = $f.Installed[$Id] } }
        }
        'Install-WinGetPackage'   = {
            param([string]$Id, [string]$MatchOption, [string]$Source, [string]$Mode, [string]$Scope, [string]$Version)
            $f = Get-Variable -Name GuildaWingetFake -Scope Global -ValueOnly
            $f.Calls.Add("install $Id $MatchOption $Source $Mode $Scope $Version")
            if ($Id -eq 'Bad.Pkg') { return [pscustomobject]@{ Status = 'InstallError'; InstallerErrorCode = 1603; ExtendedErrorCode = $null } }
            $f.Installed[$Id] = if ($Version) { $Version } else { '9.9' }
            [pscustomobject]@{ Status = 'Ok'; InstallerErrorCode = 0; ExtendedErrorCode = $null }
        }
        'Uninstall-WinGetPackage' = {
            param([string]$Id, [string]$MatchOption, [string]$Source, [string]$Mode)
            $f = Get-Variable -Name GuildaWingetFake -Scope Global -ValueOnly
            $f.Calls.Add("uninstall $Id $MatchOption $Source $Mode")
            $f.Installed.Remove($Id)
            [pscustomobject]@{ Status = 'Ok'; UninstallerErrorCode = 0; ExtendedErrorCode = $null }
        }
    }
    foreach ($name in $Stubs.Keys) { Set-Item -Path "function:global:$name" -Value $Stubs[$name] }
    function script:Invoke-Helper { param([hashtable]$Arguments) (& $Helper @Arguments) | ConvertFrom-Json }
}

AfterAll {
    foreach ($name in $Stubs.Keys) { Remove-Item -Path "function:global:$name" -ErrorAction SilentlyContinue }
    Remove-Variable -Name GuildaWingetFake -Scope Global -ErrorAction SilentlyContinue
}

Describe 'Invoke-GuildaWinget.ps1' {
    BeforeEach { $Fake.Installed.Clear(); $Fake.Calls.Clear() }

    It 'reports the installed version, or nothing' {
        (Invoke-Helper @{ Action = 'Get'; Id = 'Git.Git' }).installed_version | Should -BeNullOrEmpty
        $Fake.Installed['Git.Git'] = '2.52.0'
        $r = Invoke-Helper @{ Action = 'Get'; Id = 'Git.Git' }
        $r.ok | Should -BeTrue
        $r.installed_version | Should -Be '2.52.0'
    }

    It 'installs machine-wide, silently, from the winget source with an exact id' {
        $r = Invoke-Helper @{ Action = 'Install'; Id = 'VideoLAN.VLC'; Version = '3.0.21' }
        $r.ok | Should -BeTrue
        $r.installed_version | Should -Be '3.0.21'
        @($Fake.Calls) | Should -Be @('install VideoLAN.VLC Equals winget Silent SystemOrUnknown 3.0.21')
    }

    It 'uninstalls' {
        $Fake.Installed['A.B'] = '1'
        $r = Invoke-Helper @{ Action = 'Uninstall'; Id = 'A.B' }
        $r.ok | Should -BeTrue
        $r.installed_version | Should -BeNullOrEmpty
        @($Fake.Calls) | Should -Be @('uninstall A.B Equals winget Silent')
    }

    It 'reports a failed install with its status' {
        $r = Invoke-Helper @{ Action = 'Install'; Id = 'Bad.Pkg' }
        $r.ok | Should -BeFalse
        $r.status | Should -Be 'InstallError'
        $r.detail | Should -Match '1603'
    }

    It 'refuses values that are not plain ids or versions' -ForEach @(
        @{ Action = 'Install'; Id = '--override' }, @{ Action = 'Install'; Id = 'A.B'; Version = '-x' },
        @{ Action = 'Remove'; Id = 'A.B' }
    ) {
        $arguments = $_
        { & $Helper @arguments } | Should -Throw
        $Fake.Calls.Count | Should -Be 0
    }
}
