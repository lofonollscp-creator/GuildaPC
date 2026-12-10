# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
    GuildaOS assistant in the terminal (spec 8.6, ADR-0014).
.DESCRIPTION
    Ctrl+G (Enable-GuildaKeyHandler) sends the typed line to the assistant and puts the command it suggests
    in its place, for the user to read and run with Enter, or not. Nothing runs on its own: the CLI call
    ('guilda suggest') has no tools. On an empty line Ctrl+G explains the last error instead.
    Install-GuildaTerminalProfile adds a "GuildaOS" profile to Windows Terminal (a JSON fragment).
#>
#Requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:GuildaCommand = 'guilda'
# Windows Terminal's namespace for fragment profile GUIDs (learn.microsoft.com, JSON fragment extensions).
$script:FragmentNamespace = [guid]'f65ddb7e-706b-4499-8a50-40313caf510a'
$script:AppName = 'GuildaOS'

function Invoke-GuildaCli {
    <# Run the guilda CLI; returns its exit code and output (stdout and stderr, trimmed). #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string[]]$ArgumentList,
        [string]$InputText
    )
    $exe = Get-Command -Name $script:GuildaCommand -CommandType Application -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if (-not $exe) {
        throw "'$script:GuildaCommand' was not found on PATH: install guilda-cli first (docs/user/en/terminal.md)."
    }
    $output = if ($PSBoundParameters.ContainsKey('InputText')) {
        $InputText | & $exe.Source @ArgumentList 2>&1
    } else {
        & $exe.Source @ArgumentList 2>&1
    }
    [pscustomobject]@{
        ExitCode = $LASTEXITCODE
        Output   = ((@($output) | ForEach-Object { "$_" }) -join "`n").Trim()
    }
}

function Get-GuildaCommandSuggestion {
    <#
    .SYNOPSIS
        One PowerShell command line for a request in plain language. It is only returned, never run.
    .OUTPUTS
        The command line, or a line starting with '# ' that says why there is none.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory, Position = 0)][string]$Request,
        [string]$WorkingDirectory = (Get-Location).ProviderPath
    )
    $result = Invoke-GuildaCli -ArgumentList @('suggest', '--cwd', $WorkingDirectory, '--', $Request)
    if ($result.ExitCode -eq 0 -or $result.Output.StartsWith('#')) {
        return $result.Output
    }
    if ($result.ExitCode -eq 3) {
        return '# The assistant gave no command for that.'
    }
    return "# guilda failed: $($result.Output)"
}

function Format-GuildaErrorText {
    <# An error as the assistant should read it: the command line, the message and where it came from. #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][System.Management.Automation.ErrorRecord]$ErrorRecord)
    $lines = [System.Collections.Generic.List[string]]::new()
    if ($ErrorRecord.InvocationInfo -and $ErrorRecord.InvocationInfo.Line) {
        $lines.Add("Command: $($ErrorRecord.InvocationInfo.Line.Trim())")
    }
    $lines.Add("Error: $($ErrorRecord.Exception.Message)")
    $lines.Add("Category: $($ErrorRecord.CategoryInfo.Category); id: $($ErrorRecord.FullyQualifiedErrorId)")
    $lines -join "`n"
}

function Get-GuildaErrorExplanation {
    <#
    .SYNOPSIS
        Explain an error (the last one by default) and how to fix it.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([System.Management.Automation.ErrorRecord]$ErrorRecord)
    if (-not $ErrorRecord) {
        $errors = @(Get-Variable -Name Error -Scope Global -ValueOnly)
        $ErrorRecord = $errors | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] } |
            Select-Object -First 1
    }
    if (-not $ErrorRecord) {
        return 'There is no error to explain.'
    }
    $result = Invoke-GuildaCli -ArgumentList @('suggest', '--explain') -InputText (Format-GuildaErrorText $ErrorRecord)
    if ($result.ExitCode -ne 0) {
        return "guilda failed: $($result.Output)"
    }
    $result.Output
}

function Invoke-GuildaKeyHandler {
    <# What Ctrl+G does with the current line. $Replace puts text in the line; $Print shows text. #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyString()][string]$Line,
        [Parameter(Mandatory)][scriptblock]$Replace,
        [Parameter(Mandatory)][scriptblock]$Print
    )
    if ([string]::IsNullOrWhiteSpace($Line)) {
        & $Print (Get-GuildaErrorExplanation)
        return 'explained'
    }
    $suggestion = Get-GuildaCommandSuggestion -Request $Line
    if ($suggestion -and -not $suggestion.StartsWith('#')) {
        & $Replace $suggestion
        return 'replaced'
    }
    & $Print $suggestion
    return 'none'
}

function Enable-GuildaKeyHandler {
    <#
    .SYNOPSIS
        Bind Ctrl+G (or -Chord): a request on the line becomes a command line to review; on an empty line,
        the last error is explained.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$Chord = 'Ctrl+g')
    if (-not (Get-Command -Name Set-PSReadLineKeyHandler -ErrorAction SilentlyContinue)) {
        throw 'PSReadLine is not loaded in this session.'
    }
    if (-not $PSCmdlet.ShouldProcess($Chord, 'Bind the GuildaOS assistant')) {
        return
    }
    Set-PSReadLineKeyHandler -Chord $Chord -BriefDescription 'GuildaAI' `
        -Description 'GuildaOS: turn the request on the line into a command, or explain the last error' `
        -ScriptBlock {
            $line = $null
            $cursor = $null
            [Microsoft.PowerShell.PSConsoleReadLine]::GetBufferState([ref]$line, [ref]$cursor)
            $length = $line.Length
            $replace = { param($text) [Microsoft.PowerShell.PSConsoleReadLine]::Replace(0, $length, $text) }.GetNewClosure()
            $print = {
                param($text)
                [Console]::WriteLine()
                [Console]::WriteLine($text)
                [Microsoft.PowerShell.PSConsoleReadLine]::InvokePrompt()
            }
            $null = Invoke-GuildaKeyHandler -Line $line -Replace $replace -Print $print
        }
}

function Get-GuildaUuidV5 {
    <# RFC 4122 name-based UUID (SHA-1), with the name hashed as UTF-16LE as Windows Terminal does. #>
    [CmdletBinding()]
    [OutputType([guid])]
    param(
        [Parameter(Mandatory)][guid]$Namespace,
        [Parameter(Mandatory)][string]$Name
    )
    # .NET stores the first three fields little-endian; RFC 4122 hashes them big-endian.
    [byte[]]$ns = $Namespace.ToByteArray()
    [Array]::Reverse($ns, 0, 4); [Array]::Reverse($ns, 4, 2); [Array]::Reverse($ns, 6, 2)
    [byte[]]$data = $ns + [System.Text.Encoding]::Unicode.GetBytes($Name)
    [byte[]]$hash = [System.Security.Cryptography.SHA1]::HashData($data)
    [byte[]]$bytes = $hash[0..15]
    $bytes[6] = [byte](($bytes[6] -band 0x0F) -bor 0x50)
    $bytes[8] = [byte](($bytes[8] -band 0x3F) -bor 0x80)
    [Array]::Reverse($bytes, 0, 4); [Array]::Reverse($bytes, 4, 2); [Array]::Reverse($bytes, 6, 2)
    [guid]::new($bytes)
}

function Get-GuildaTerminalFragment {
    <# The Windows Terminal fragment: one profile that starts PowerShell with Ctrl+G bound. #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param([string]$IconPath)
    $appNamespace = Get-GuildaUuidV5 -Namespace $script:FragmentNamespace -Name $script:AppName
    $entry = [ordered]@{
        guid              = '{' + (Get-GuildaUuidV5 -Namespace $appNamespace -Name $script:AppName) + '}'
        name              = $script:AppName
        commandline       = 'pwsh.exe -NoLogo -NoExit -Command "Import-Module GuildaAI; Enable-GuildaKeyHandler"'
        startingDirectory = '%USERPROFILE%'
    }
    if ($IconPath) {
        $entry.icon = $IconPath
    }
    [ordered]@{ profiles = @($entry) }
}

function Get-GuildaFragmentFolder {
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Root)
    if (-not $Root) {
        $Root = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Microsoft/Windows Terminal/Fragments'
    }
    Join-Path $Root $script:AppName
}

function Install-GuildaTerminalProfile {
    <#
    .SYNOPSIS
        Add the GuildaOS profile to Windows Terminal for this user (a fragment; Terminal picks it up on start).
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([string])]
    param(
        [string]$IconPath,
        # The Fragments folder; the user's by default.
        [string]$Root
    )
    $folder = Get-GuildaFragmentFolder -Root $Root
    $path = Join-Path $folder 'guildaos.json'
    if (-not $PSCmdlet.ShouldProcess($path, 'Write the Windows Terminal profile')) {
        return
    }
    $null = New-Item -ItemType Directory -Path $folder -Force
    $icon = $null
    if ($IconPath -and (Test-Path -LiteralPath $IconPath -PathType Leaf)) {
        $icon = Join-Path $folder 'guilda.ico'
        Copy-Item -LiteralPath $IconPath -Destination $icon -Force
    }
    # Terminal reads fragments as UTF-8; PowerShell 7's utf8NoBOM is that, without a byte order mark.
    Get-GuildaTerminalFragment -IconPath $icon | ConvertTo-Json -Depth 5 |
        Set-Content -LiteralPath $path -Encoding utf8NoBOM
    $path
}

function Uninstall-GuildaTerminalProfile {
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$Root)
    $folder = Get-GuildaFragmentFolder -Root $Root
    if ((Test-Path -LiteralPath $folder) -and $PSCmdlet.ShouldProcess($folder, 'Remove the Windows Terminal profile')) {
        Remove-Item -LiteralPath $folder -Recurse -Force
    }
}

Export-ModuleMember -Function Get-GuildaCommandSuggestion, Get-GuildaErrorExplanation, Enable-GuildaKeyHandler,
    Get-GuildaTerminalFragment, Install-GuildaTerminalProfile, Uninstall-GuildaTerminalProfile
