# SPDX-License-Identifier: GPL-3.0-or-later
@{
    RootModule           = 'GuildaAI.psm1'
    ModuleVersion        = '1.0.0'
    GUID                 = 'ddeb0b23-902b-468e-acce-74420541ca4f'
    Author               = 'GuildaOS'
    CompanyName          = 'GuildaOS'
    Copyright            = 'GPL-3.0-or-later'
    Description          = 'GuildaOS assistant in PowerShell: Ctrl+G turns a request into a command line, or explains the last error (spec 8.6).'
    PowerShellVersion    = '7.4'
    CompatiblePSEditions = @('Core')
    FunctionsToExport    = @(
        'Get-GuildaCommandSuggestion'
        'Get-GuildaErrorExplanation'
        'Enable-GuildaKeyHandler'
        'Get-GuildaTerminalFragment'
        'Install-GuildaTerminalProfile'
        'Uninstall-GuildaTerminalProfile'
    )
    CmdletsToExport      = @()
    VariablesToExport    = @()
    AliasesToExport      = @()
    PrivateData          = @{
        PSData = @{
            # Set by tools/release (Set-GuildaVersion): empty for a final release, e.g. 'rc1' otherwise.
            Prerelease = 'rc1'
        }
    }
}
