# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
    Local packages (W9, ADR-0018): the persistent changes the user, or the assistant, makes to GuildaOS.
.DESCRIPTION
    A local package is one folder, laid out the same in the user's git repository, in the machine overlay
    (%ProgramData%\GuildaOS\overlay\packages) and in an ISO (%ProgramData%\GuildaOS\layer\local):

        Guilda.Local.<Name>\
            package.psd1               a provisioning profile: Name, Version, Description, Includes, Overrides, Settings
            Guilda.Local.<Name>.psm1   optional PowerShell module (its folder name = module name, so the folder
            Guilda.Local.<Name>.psd1   holding all packages can go on PSModulePath)
            README.md                  optional
            files\...                  data for File settings (no scripts or binaries)

    Test-GuildaLocalPackage checks everything a package may contain; it never runs the package's code. The
    module checks are a guard rail, not a sandbox: they refuse the obvious ways to reach the protections
    GuildaOS never touches, to run downloaded or generated code, or to elevate.
#>
#Requires -Version 7.4
Set-StrictMode -Version Latest

Import-Module (Join-Path $PSScriptRoot '../modules/Guilda.Provision/Guilda.Provision.psm1')

$script:NamePattern = '^Guilda\.Local\.[A-Z][A-Za-z0-9]{1,39}$'
$script:VersionPattern = '^\d{1,4}\.\d{1,4}\.\d{1,6}$'
$script:PackageKeys = 'Name', 'Version', 'Description', 'Includes', 'Overrides', 'Settings'
$script:MaxFiles = 64
# Small enough to travel inline to GuildaPrivSvc (overlay.apply, base64 in one pipe message).
$script:MaxFileBytes = 256KB
$script:MaxTotalBytes = 512KB
$script:DataExtensions = '.txt', '.md', '.json', '.xml', '.toml', '.yaml', '.yml', '.ini', '.cfg', '.css', '.png', '.jpg', '.jpeg', '.bmp', '.ico', '.svg'

# Commands a local module may not call (names compared without path, module prefix or .exe).
$script:ForbiddenCommands = @(
    # Defender, firewall, SmartScreen, BitLocker, TPM, boot and recovery
    'set-mppreference', 'add-mppreference', 'remove-mppreference', 'set-netfirewallprofile', 'set-netfirewallsetting',
    'disable-netfirewallrule', 'remove-netfirewallrule', 'netsh', 'bcdedit', 'bcdboot', 'reagentc', 'manage-bde',
    'disable-bitlocker', 'suspend-bitlocker', 'clear-tpm', 'vssadmin', 'wbadmin',
    # Disks and partitions
    'format-volume', 'clear-disk', 'initialize-disk', 'new-partition', 'remove-partition', 'resize-partition',
    'set-partition', 'set-disk', 'diskpart',
    # Accounts, credentials, ownership and ACLs
    'new-localuser', 'set-localuser', 'remove-localuser', 'enable-localuser', 'add-localgroupmember',
    'remove-localgroupmember', 'net', 'net1', 'takeown', 'icacls', 'set-acl', 'cmdkey',
    # Running other code: generated, downloaded, elevated, remote or in another interpreter
    'invoke-expression', 'iex', 'add-type', 'invoke-command', 'icm', 'start-job', 'start-threadjob', 'new-pssession',
    'enter-pssession', 'invoke-webrequest', 'iwr', 'curl', 'wget', 'invoke-restmethod', 'irm', 'start-bitstransfer',
    'powershell', 'pwsh', 'cmd', 'wscript', 'cscript', 'mshta', 'rundll32', 'regsvr32', 'msiexec', 'wmic', 'certutil',
    'bitsadmin', 'set-executionpolicy', 'unblock-file',
    # System configuration outside the policy engine
    'reg', 'regedit', 'sc', 'set-service', 'stop-service', 'schtasks', 'register-scheduledtask', 'set-scheduledtask'
)
# .NET types that give a way around the command checks.
$script:ForbiddenTypes = @(
    'reflection.assembly', 'runtime.interopservices.marshal', 'microsoft.win32.registry', 'microsoft.win32.registrykey',
    'diagnostics.process', 'diagnostics.processstartinfo', 'management.automation.scriptblock', 'scriptblock',
    'management.automation.powershell', 'powershell', 'net.webclient', 'net.http.httpclient', 'activator',
    'appdomain', 'reflection.emit.assemblybuilder', 'io.compression.zipfile'
)
# Text that points at what GuildaOS never changes (registry areas, switches, encoded commands).
$script:ForbiddenText = @(
    'Windows Defender', 'DisableAntiSpyware', 'EnableLUA', 'ConsentPromptBehavior', 'SmartScreen', 'EnableFirewall',
    'FirewallPolicy', 'DeviceGuard', 'HypervisorEnforcedCodeIntegrity', 'Control\Lsa', 'HKLM:\SAM', 'HKLM:\SECURITY',
    'Policies\GuildaOS', 'NoAutoUpdate', 'DisableWindowsUpdateAccess', '-EncodedCommand', 'GuildaPrivSvc'
)
$script:ManifestDeniedKeys = 'ScriptsToProcess', 'RequiredAssemblies', 'NestedModules', 'TypesToProcess', 'FormatsToProcess', 'DscResourcesToExport', 'RequiredModules'

function Test-GuildaLocalPackageName {
    <# .SYNOPSIS True when the text is a valid local package name (Guilda.Local.<Name>). #>
    [OutputType([bool])]
    param([AllowEmptyString()][string]$Name)
    $Name -cmatch $script:NamePattern
}

function Find-GuildaForbiddenCode {
    <#
    .SYNOPSIS
        Scans PowerShell source with the parser (never running it) and returns one finding per problem.
    .OUTPUTS
        Objects with Line, Rule and Text. No output means nothing was found.
    #>
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text, [string]$FileName = 'module')
    $tokens = $null; $errors = $null
    $ast = [Management.Automation.Language.Parser]::ParseInput($Text, $FileName, [ref]$tokens, [ref]$errors)
    $found = [Collections.Generic.List[object]]::new()
    $add = { param($Extent, [string]$Rule, [string]$Detail) $found.Add([pscustomobject]@{ Line = $Extent.StartLineNumber; Rule = $Rule; Text = $Detail }) }
    foreach ($e in @($errors)) { & $add $e.Extent 'syntax' $e.Message }

    foreach ($cmd in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] }, $true)) {
        $name = $cmd.GetCommandName()
        if (-not $name) {
            if ($cmd.CommandElements[0] -isnot [Management.Automation.Language.ScriptBlockExpressionAst]) {
                & $add $cmd.Extent 'dynamic-invocation' "a command whose name is computed at run time: $($cmd.Extent.Text)"
            }
            continue
        }
        $short = ($name -split '[\\/]')[-1].ToLowerInvariant() -replace '\.(exe|com|cmd|bat)$', ''
        if ($short -in $script:ForbiddenCommands) { & $add $cmd.Extent 'forbidden-command' $name }
        if ($short -in 'start-process', 'saps', 'start') {
            foreach ($p in $cmd.CommandElements | Where-Object { $_ -is [Management.Automation.Language.CommandParameterAst] }) {
                if ($p.ParameterName.Length -ge 2 -and 'verb'.StartsWith($p.ParameterName, [StringComparison]::OrdinalIgnoreCase)) { & $add $cmd.Extent 'elevation' 'Start-Process -Verb (RunAs elevates)' }
            }
        }
    }
    foreach ($t in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.TypeExpressionAst] -or $n -is [Management.Automation.Language.TypeConstraintAst] }, $true)) {
        $type = $t.TypeName.FullName.ToLowerInvariant() -replace '^system\.', ''
        if ($type -in $script:ForbiddenTypes) { & $add $t.Extent 'forbidden-type' "[$($t.TypeName.FullName)]" }
    }
    foreach ($v in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.VariableExpressionAst] }, $true)) {
        if ($v.VariablePath.UserPath -eq 'ExecutionContext') { & $add $v.Extent 'dynamic-invocation' '$ExecutionContext gives access to the command runner' }
    }
    foreach ($s in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.StringConstantExpressionAst] -or $n -is [Management.Automation.Language.ExpandableStringExpressionAst] }, $true)) {
        $value = $s.Value
        foreach ($f in $script:ForbiddenText) {
            if ($value.IndexOf($f, [StringComparison]::OrdinalIgnoreCase) -ge 0) { & $add $s.Extent 'forbidden-text' $f }
        }
    }
    # Each finding once (nested strings are visited twice).
    @($found | Sort-Object Line, Rule, Text -Unique)
}

function Test-GuildaLocalPackage {
    <#
    .SYNOPSIS
        Checks a local package folder and returns a report; never throws for problems in the package.
    .PARAMETER Analyzer
        Require: PSScriptAnalyzer must be installed and report nothing. IfAvailable: run it when installed.
        Skip: do not run it (tests).
    .OUTPUTS
        Name, Version, Ok, Problems (strings), Files (Path, Sha256, Bytes), HasModule.
    #>
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$Path,
        [ValidateSet('Require', 'IfAvailable', 'Skip')][string]$Analyzer = 'Require',
        [string]$ProfilesRoot = (Join-Path $PSScriptRoot '../profiles'),
        [string]$AnalyzerSettings = (Join-Path $PSScriptRoot '../../PSScriptAnalyzerSettings.psd1')
    )
    $problems = [Collections.Generic.List[string]]::new()
    $files = [Collections.Generic.List[object]]::new()
    $root = [IO.Path]::GetFullPath($Path)
    $name = Split-Path -Leaf $root
    $report = { [pscustomobject]@{ Name = $name; Version = $version; Ok = ($problems.Count -eq 0); Problems = @($problems); Files = @($files | Sort-Object Path -Culture ''); HasModule = $hasModule } }
    $version = $null; $hasModule = $false

    if (-not (Test-Path -LiteralPath $root -PathType Container)) { $problems.Add("$root is not a folder."); return & $report }
    if (-not (Test-GuildaLocalPackageName $name)) { $problems.Add("The folder name must look like Guilda.Local.MyTools (letters and digits after 'Guilda.Local.')."); return & $report }

    # --- files: an allowlist, sizes, no links
    $total = 0
    foreach ($item in Get-ChildItem -LiteralPath $root -Recurse -Force) {
        $rel = [IO.Path]::GetRelativePath($root, $item.FullName).Replace('\', '/')
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { $problems.Add("${rel}: links and junctions are not allowed."); continue }
        if ($item.PSIsContainer) {
            if ($rel -ne 'files' -and $rel -notlike 'files/*') { $problems.Add("${rel}: only a 'files' folder is allowed.") }
            continue
        }
        $allowed = $rel -in 'package.psd1', "$name.psm1", "$name.psd1", 'README.md' -or
            ($rel -like 'files/*' -and [IO.Path]::GetExtension($rel).ToLowerInvariant() -in $script:DataExtensions)
        if (-not $allowed) { $problems.Add("${rel}: not allowed in a local package (only package.psd1, the module, README.md and data under files/)."); continue }
        if ($rel -match '[^A-Za-z0-9._/-]') { $problems.Add("${rel}: use letters, digits, '.', '_' and '-' in file names.") }
        if ($item.Length -gt $script:MaxFileBytes) { $problems.Add("${rel}: larger than 256 KiB.") }
        $total += $item.Length
        $files.Add([pscustomobject]@{ Path = $rel; Sha256 = (Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256).Hash; Bytes = $item.Length })
    }
    if ($files.Count -gt $script:MaxFiles) { $problems.Add("More than $($script:MaxFiles) files.") }
    if ($total -gt $script:MaxTotalBytes) { $problems.Add('More than 512 KiB in all.') }

    # --- package.psd1: a profile with a few extra rules
    $packageFile = Join-Path $root 'package.psd1'
    if (-not (Test-Path -LiteralPath $packageFile -PathType Leaf)) { $problems.Add('package.psd1 is missing.'); return & $report }
    try { $data = Import-PowerShellDataFile -LiteralPath $packageFile } catch { $problems.Add("package.psd1: $($_.Exception.Message)"); return & $report }
    foreach ($k in $data.Keys) { if ($k -notin $script:PackageKeys) { $problems.Add("package.psd1: unknown key '$k'.") } }
    if ($data['Name'] -cne $name) { $problems.Add("package.psd1: Name must be '$name' (the folder name).") }
    $version = $data['Version']
    if ("$version" -notmatch $script:VersionPattern) { $problems.Add('package.psd1: Version must look like 1.0.0.') }
    if (-not $data['Description'] -or "$($data.Description)".Length -gt 500) { $problems.Add('package.psd1: Description is required (at most 500 characters).') }
    foreach ($inc in @($data['Includes'] | Where-Object { $_ })) {
        if ($inc -notmatch '^[a-z0-9][a-z0-9-]{0,31}$' -or -not (Test-Path -LiteralPath (Join-Path $ProfilesRoot "$inc.psd1"))) { $problems.Add("package.psd1: Includes names an unknown profile '$inc'.") }
    }
    $overrides = @($data['Overrides'] | Where-Object { $_ })
    $prefix = 'local.' + $name.Substring('Guilda.Local.'.Length).ToLowerInvariant() + '.'
    foreach ($s in @($data['Settings'] | Where-Object { $null -ne $_ })) {
        if ($s -isnot [hashtable]) { $problems.Add('package.psd1: every setting must be a hashtable.'); continue }
        try { Test-GuildaSettingDefinition -Setting $s -Source $name } catch { $problems.Add($_.Exception.Message); continue }
        if ($s.Id -notin $overrides -and -not $s.Id.StartsWith($prefix)) { $problems.Add("$($s.Id): own settings are named '$prefix<something>'; to replace a shipped setting, list its Id in Overrides.") }
        if ($s.Type -eq 'PowerShellModule') { $problems.Add("$($s.Id): the module setting is added automatically; do not declare it.") }
        if ($s.Type -eq 'File') {
            if ($s.Source -notlike 'files/*' -or $s.Source -match '\.\.' ) { $problems.Add("$($s.Id): Source must be a file under files/.") }
            elseif (-not (Test-Path -LiteralPath (Join-Path $root $s.Source) -PathType Leaf)) { $problems.Add("$($s.Id): $($s.Source) does not exist.") }
        }
        if ($s.Type -eq 'Registry') {
            foreach ($f in $script:ForbiddenText) { if ("$($s.Path)\$($s.Name)".IndexOf($f, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $problems.Add("$($s.Id): GuildaOS never changes '$f'.") } }
        }
    }

    # --- the module
    $psm1 = Join-Path $root "$name.psm1"
    $psd1 = Join-Path $root "$name.psd1"
    $hasModule = Test-Path -LiteralPath $psm1 -PathType Leaf
    if ((Test-Path -LiteralPath $psd1 -PathType Leaf) -and -not $hasModule) { $problems.Add("$name.psd1 without $name.psm1.") }
    if ($hasModule) {
        foreach ($f in Find-GuildaForbiddenCode -Text (Get-Content -Raw -LiteralPath $psm1) -FileName "$name.psm1") {
            $problems.Add("$name.psm1 line $($f.Line): $($f.Rule): $($f.Text)")
        }
        if (Test-Path -LiteralPath $psd1 -PathType Leaf) {
            try {
                $manifest = Import-PowerShellDataFile -LiteralPath $psd1
                foreach ($k in $script:ManifestDeniedKeys) { if ($manifest.ContainsKey($k)) { $problems.Add("${name}.psd1: $k is not allowed (it loads more than the module).") } }
                if ($manifest['RootModule'] -and $manifest.RootModule -ne "$name.psm1") { $problems.Add("${name}.psd1: RootModule must be $name.psm1.") }
            } catch { $problems.Add("${name}.psd1: $($_.Exception.Message)") }
        }
        if ($Analyzer -ne 'Skip') {
            $pssa = Get-Module -ListAvailable PSScriptAnalyzer | Select-Object -First 1
            if (-not $pssa) {
                if ($Analyzer -eq 'Require') { $problems.Add('PSScriptAnalyzer is not installed: Install-PSResource PSScriptAnalyzer -Scope CurrentUser') }
            } else {
                Import-Module $pssa -ErrorAction Stop
                $settings = if (Test-Path -LiteralPath $AnalyzerSettings) { $AnalyzerSettings } else { $null }
                $found = if ($settings) { Invoke-ScriptAnalyzer -Path $psm1 -Settings $settings } else { Invoke-ScriptAnalyzer -Path $psm1 -Severity Error, Warning }
                foreach ($r in @($found)) { $problems.Add("$name.psm1 line $($r.Line): $($r.RuleName): $($r.Message)") }
            }
        }
    }
    & $report
}

function ConvertTo-GuildaSettingText {
    <# .SYNOPSIS One line describing a setting (keys sorted, descriptions left out), to compare shipped and local. #>
    [OutputType([string])]
    param([Parameter(Mandatory)][hashtable]$Setting)
    $parts = foreach ($k in ($Setting.Keys | Where-Object { $_ -notin 'Description', 'Explain', 'Linux', 'SourceRoot' } | Sort-Object)) {
        "$k=$(ConvertTo-Json -InputObject $Setting[$k] -Compress -Depth 4)"
    }
    $parts -join '; '
}

function Get-GuildaLocalPackage {
    <#
    .SYNOPSIS
        Loads a checked local package as a provisioning definition (the shape Get-GuildaProfile returns).
    .DESCRIPTION
        Includes are resolved from the shipped profiles; a package setting whose Id is in Overrides replaces
        the included setting with that Id (and must replace one). File sources point into the package, and a
        package with a module gets a 'PowerShellModule' setting that installs it for all users.
    #>
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$LocalRoot,
        [string]$ProfilesRoot = (Join-Path $PSScriptRoot '../profiles'),
        [ValidateSet('Require', 'IfAvailable', 'Skip')][string]$Analyzer = 'IfAvailable'
    )
    if (-not (Test-GuildaLocalPackageName $Name)) { throw "'$Name' is not a local package name (Guilda.Local.<Name>)." }
    $dir = Join-Path $LocalRoot $Name
    $check = Test-GuildaLocalPackage -Path $dir -Analyzer $Analyzer -ProfilesRoot $ProfilesRoot
    if (-not $check.Ok) { throw "Local package '$Name' is not valid:`n - $($check.Problems -join "`n - ")" }
    $data = Import-PowerShellDataFile -LiteralPath (Join-Path $dir 'package.psd1')

    $settings = [Collections.Generic.List[hashtable]]::new()
    $notices = [Collections.Generic.List[string]]::new()
    foreach ($inc in @($data['Includes'] | Where-Object { $_ })) {
        $child = Get-GuildaProfile -Name $inc -ProfilesRoot $ProfilesRoot
        foreach ($s in $child.Settings) { $settings.Add($s) }
        foreach ($n in $child.LegalNotices) { if ($n -notin $notices) { $notices.Add($n) } }
    }
    $overrides = @($data['Overrides'] | Where-Object { $_ })
    $overridden = [Collections.Generic.List[string]]::new()
    $diff = [Collections.Generic.List[object]]::new()
    foreach ($s in @($data['Settings'] | Where-Object { $null -ne $_ })) {
        $copy = @{} + $s
        if ($copy.Type -eq 'File') { $copy['SourceRoot'] = $dir }
        if ($copy.Id -in $overrides) {
            $index = -1
            for ($i = 0; $i -lt $settings.Count; $i++) { if ($settings[$i].Id -eq $copy.Id) { $index = $i; break } }
            if ($index -lt 0) { throw "Local package '$Name': Overrides lists '$($copy.Id)', which no included profile has." }
            $diff.Add([pscustomobject]@{ Id = $copy.Id; Shipped = (ConvertTo-GuildaSettingText $settings[$index]); Local = (ConvertTo-GuildaSettingText $copy) })
            $settings[$index] = $copy
            $overridden.Add($copy.Id)
        } else {
            $settings.Add($copy)
        }
    }
    if ($check.HasModule) {
        $settings.Add(@{ Id = 'local.' + $Name.Substring('Guilda.Local.'.Length).ToLowerInvariant() + '.module'; Type = 'PowerShellModule'
                Name = $Name; SourceRoot = $dir; Description = "PowerShell module $Name for all users" })
    }
    $dupes = $settings | Group-Object { $_.Id } | Where-Object Count -GT 1
    if ($dupes) { throw "Duplicate setting Id(s) in local package '$Name': $(($dupes.Name) -join ', ')" }
    @{ Name = $Name; Description = $data.Description; Version = $data.Version; Settings = @($settings); LegalNotices = @($notices); Overridden = @($overridden); OverrideDiff = @($diff) }
}

# =================================================================================================
# Export this PC as a local package (W11, ADR-0022): a role you set up once, applied on other PCs
# =================================================================================================

function Get-GuildaWinGetExportId {
    <#
    .SYNOPSIS
        The package ids of the winget community source in a 'winget export' JSON file, sorted and unique.
        Other sources (msstore) and ids that do not look like winget ids are left out.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory)][string]$Path)
    $data = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable
    $ids = foreach ($src in @($data['Sources'])) {
        if ("$($src['SourceDetails']['Name'])" -ne 'winget') { continue }
        foreach ($p in @($src['Packages'])) {
            $id = [string]$p['PackageIdentifier']
            if ($id -match '^[A-Za-z0-9][A-Za-z0-9.+_-]{1,127}$') { $id }
        }
    }
    @($ids | Sort-Object -Unique -Culture '')
}

function ConvertTo-GuildaMachinePackageText {
    <#
    .SYNOPSIS
        The package.psd1 text of a local package that includes shipped profiles and installs a list of winget
        packages. Ids already in the included profiles are left out, so the package holds only what this PC
        added. Pure: no files are read or written.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][ValidatePattern('^Guilda\.Local\.[A-Z][A-Za-z0-9]{1,39}$')][string]$Name,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$PackageId,
        [string[]]$Includes = @('standard'),
        [string]$Description = 'Exported from a GuildaOS PC.',
        [string]$ProfilesRoot = (Join-Path $PSScriptRoot '../profiles')
    )
    $shipped = @{}
    foreach ($inc in $Includes) {
        foreach ($s in (Get-GuildaProfile -Name $inc -ProfilesRoot $ProfilesRoot).Settings | Where-Object { $_.Type -eq 'WinGetPackage' }) { $shipped[$s.PackageId] = $true }
    }
    $prefix = 'local.' + $Name.Substring('Guilda.Local.'.Length).ToLowerInvariant() + '.'
    $q = { param([string]$t) "'" + $t.Replace("'", "''") + "'" }
    $lines = [Collections.Generic.List[string]]::new()
    $lines.Add('# SPDX-License-Identifier: GPL-3.0-or-later')
    $lines.Add("# Made by Export-GuildaMachineProfile.ps1 on $((Get-Date).ToString('yyyy-MM-dd')). Edit it freely; check it with Test-GuildaLocalPackage.ps1.")
    $lines.Add('@{')
    $lines.Add("    Name        = $(& $q $Name)")
    $lines.Add("    Version     = '1.0.0'")
    $lines.Add("    Description = $(& $q ($Description.Substring(0, [math]::Min(500, $Description.Length))))")
    $lines.Add("    Includes    = @($((@($Includes) | ForEach-Object { & $q $_ }) -join ', '))")
    $lines.Add('    Settings    = @(')
    $used = @{}
    foreach ($id in @($PackageId | Sort-Object -Unique -Culture '')) {
        if ($shipped.ContainsKey($id)) { continue }
        $slug = ($id.ToLowerInvariant() -replace '[^a-z0-9.-]', '-').Trim('.-')
        $settingId = ($prefix + 'app.' + $slug)
        if ($settingId.Length -gt 80) { $settingId = $settingId.Substring(0, 80).TrimEnd('.-') }
        if ($used.ContainsKey($settingId)) { continue }
        $used[$settingId] = $true
        $lines.Add("        @{ Id = $(& $q $settingId); Type = 'WinGetPackage'; PackageId = $(& $q $id); Scope = 'Any'")
        $lines.Add("            Description = $(& $q "$id (installed on the PC this package was exported from).") }")
    }
    $lines.Add('    )')
    $lines.Add('}')
    ($lines -join "`n") + "`n"
}

Export-ModuleMember -Function Test-GuildaLocalPackageName, Find-GuildaForbiddenCode, Test-GuildaLocalPackage, Get-GuildaLocalPackage,
    Get-GuildaWinGetExportId, ConvertTo-GuildaMachinePackageText
