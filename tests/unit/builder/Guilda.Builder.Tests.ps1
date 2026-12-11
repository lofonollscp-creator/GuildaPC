# SPDX-License-Identifier: GPL-3.0-or-later
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.6.0' }
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '', Justification = 'Test fixtures with dummy passwords.')]
param()

# The builder runs its real stage scripts against fakes of DISM, the ISO mount, robocopy, downloads,
# signatures and oscdimg, so the whole 01..10 pipeline is exercised on any OS.

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
    $env:GUILDA_LOG_DIR = Join-Path ([IO.Path]::GetTempPath()) "guilda-test-logs-$([guid]::NewGuid())"
    Import-Module (Join-Path $RepoRoot 'builder/Guilda.Builder.psm1') -Force
    $script:StagesRoot = Join-Path $RepoRoot 'builder/stages'

    function script:New-Sha {
        param([string]$Text)
        $bytes = [Text.Encoding]::UTF8.GetBytes($Text)
        [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
    }

    function script:Write-UpdateManifest {
        param([string]$Path, [object[]]$Updates)
        @{ schemaVersion = 1; description = 'test'; updates = @($Updates) } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $Path
    }

    function script:New-Update {
        param([string]$Kb, [string]$Kind, [int]$Order, [string]$Content = "payload-$Kb", [string]$Version = '26H2')
        [ordered]@{
            kb = $Kb; title = "Update $Kb"; kind = $Kind; order = $Order; windowsVersion = $Version; arch = 'x64'
            url = "https://catalog.s.download.windowsupdate.com/d/msdownload/update/software/secu/2026/12/windows11.0-$($Kb.ToLower())-x64.msu"
            fileName = "windows11.0-$($Kb.ToLower())-x64.msu"; sha256 = (New-Sha $Content); source = 'https://www.catalog.update.microsoft.com'; verifiedOn = '2026-12-10'
        }
    }

    function script:Initialize-FakeBuilder {
        param([switch]$Esd)
        $script:UseEsd = [bool]$Esd
        $script:Calls = [System.Collections.Generic.List[string]]::new()
        $script:Packages = [System.Collections.Generic.List[string]]::new()
        $script:RemovedAppx = [System.Collections.Generic.List[string]]::new()
        $script:Payloads = @{}

        Mock -ModuleName Guilda.Builder Test-GuildaIsAdministrator { $true }
        Mock -ModuleName Guilda.Builder Get-GuildaFreeSpaceGB { 120 }
        Mock -ModuleName Guilda.Builder Find-GuildaOscdimg { 'C:\adk\oscdimg.exe' }
        Mock -ModuleName Guilda.Builder Assert-GuildaIsoHash { [pscustomobject]@{ Path = $Path; Sha256 = ('ab' * 32); Verified = $true } }
        Mock -ModuleName Guilda.Builder Test-GuildaMicrosoftSignature { $true }
        Mock -ModuleName Guilda.Builder Test-GuildaPublisherSignature { $true }
        Mock -ModuleName Guilda.Builder Mount-GuildaIso { $script:Calls.Add('mount-iso'); 'X:\' }
        Mock -ModuleName Guilda.Builder Dismount-GuildaIso { $script:Calls.Add('dismount-iso') }
        Mock -ModuleName Guilda.Builder Copy-GuildaDirectory {
            $script:Calls.Add("copy:$Source")
            if ($Source -eq 'X:\') {
                $wimName = if ($script:UseEsd) { 'install.esd' } else { 'install.wim' }
                foreach ($f in "sources/$wimName", 'boot/etfsboot.com', 'efi/microsoft/boot/efisys.bin', 'efi/microsoft/boot/efisys_noprompt.bin', 'setup.exe') {
                    $p = Join-Path $Destination $f
                    $null = New-Item -ItemType Directory -Path (Split-Path -Parent $p) -Force
                    Set-Content -LiteralPath $p -Value $f
                }
            }
        }
        Mock -ModuleName Guilda.Builder Get-GuildaWimImage { @([pscustomobject]@{ Index = 1; Name = 'Windows 11 Home' }, [pscustomobject]@{ Index = 6; Name = 'Windows 11 Pro' }) }
        Mock -ModuleName Guilda.Builder Export-GuildaWimImage { $script:Calls.Add("export:$SourceIndex"); Set-Content -LiteralPath $DestinationImagePath -Value 'exported wim' }
        Mock -ModuleName Guilda.Builder Mount-GuildaWim { $script:Calls.Add("mount-wim:$Index"); $null = New-Item -ItemType Directory -Path $MountDir -Force }
        Mock -ModuleName Guilda.Builder Dismount-GuildaWim { $script:Calls.Add($(if (Get-Variable -Name Save -ValueOnly -ErrorAction Ignore) { 'dismount-save' } else { 'dismount-discard' })) }
        Mock -ModuleName Guilda.Builder Save-GuildaDownload {
            $script:Calls.Add("download:$(Split-Path -Leaf $Destination)")
            $null = New-Item -ItemType Directory -Path (Split-Path -Parent $Destination) -Force
            [IO.File]::WriteAllText($Destination, $script:Payloads[$Url])
        }
        Mock -ModuleName Guilda.Builder Add-GuildaImagePackage { $script:Packages.Add($PackagePath) }
        Mock -ModuleName Guilda.Builder Get-GuildaImageAppx {
            'Microsoft.BingNews', 'Microsoft.Copilot', 'Microsoft.WindowsStore', 'Microsoft.DesktopAppInstaller' |
                ForEach-Object { [pscustomobject]@{ DisplayName = $_; PackageName = "$($_)_1.0.0.0_neutral__8wekyb3d8bbwe" } }
        }
        Mock -ModuleName Guilda.Builder Remove-GuildaImageAppx { $script:RemovedAppx.Add($PackageName) }
        Mock -ModuleName Guilda.Builder Get-GuildaImageFeatureState { if ($FeatureName -eq 'Recall') { 'Enabled' } else { 'Absent' } }
        Mock -ModuleName Guilda.Builder Disable-GuildaImageFeature { $script:Calls.Add("disable:$FeatureName") }
        Mock -ModuleName Guilda.Builder Add-GuildaImageDriver { $script:Calls.Add('drivers') }
        Mock -ModuleName Guilda.Builder Invoke-GuildaComponentCleanup { $script:Calls.Add('cleanup') }
        Mock -ModuleName Guilda.Builder Invoke-GuildaOscdimg { $script:Calls.Add('oscdimg'); $script:OscdimgArgs = $ArgumentList; Set-Content -LiteralPath $ArgumentList[-1] -Value 'iso' }
    }

    function script:New-TestContext {
        param([switch]$WithUnattend, [string]$FirstLogonProfile = 'base')
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $root
        $msi = Join-Path $root 'PowerShell-7-win-x64.msi'
        Set-Content -LiteralPath $msi -Value 'msi'
        $iso = Join-Path $root 'win11.iso'
        Set-Content -LiteralPath $iso -Value 'iso'
        $ctx = @{
            BuildId = 'test-1'; RepoRoot = $RepoRoot; WorkDir = (Join-Path $root 'work'); ExtractDir = (Join-Path $root 'work/media')
            MountDir = (Join-Path $root 'work/mount'); UpdatesDir = (Join-Path $root 'cache'); OutputDir = (Join-Path $root 'out')
            IsoPath = $iso; ExpectedSha256 = ('ab' * 32); IsoManifestPath = (Join-Path $RepoRoot 'builder/manifests/iso-hashes.json')
            UpdatesManifestPath = (Join-Path $root 'updates.json'); ImageName = 'Windows 11 Pro'; WindowsVersion = '26H2'
            FirstLogonProfile = $FirstLogonProfile; DebloatProfile = 'base'; PowerShellMsiPath = $msi; DriverPath = $null; AdkRoot = $null
            NoBootPrompt = $true; Label = 'GUILDAOS_W11'; MinFreeGB = 40; GitCommit = 'abc1234'; Mounted = $false
        }
        if ($WithUnattend) {
            $ctx.Unattend = @{ UserName = 'guilda'; Password = (ConvertTo-SecureString 'Corr3ct-Horse' -AsPlainText -Force); UILanguage = 'es-ES'
                ComputerName = 'GUILDAOS'; DiskMode = 'WipeDisk0'; ConfirmWipeDisk0 = $true; ForcePasswordChange = $true }
            $ctx.WantsUnattend = $true
        }
        $ctx
    }

    function script:New-TestBundle {
        # A minimal release zip like Complete-GuildaReleaseBundle writes: one folder with manifest.json,
        # zipped with its folder, and SHA256SUMS next to it.
        param([string]$Version = (Get-Content -Raw (Join-Path $RepoRoot 'VERSION')).Trim(), [string]$Python = '3.14',
            [string[]]$Components = @('Layer', 'Wheelhouse', 'PrivSvc', 'Shell', 'Terminal', 'Chat'), [scriptblock]$Tamper)
        Import-Module (Join-Path $RepoRoot 'tools/release/Guilda.Bundle.psm1') -Force
        $root = Join-Path $TestDrive "bundle-$([guid]::NewGuid().ToString('N'))"
        $name = "GuildaOS-$Version-win-x64"
        $folder = Join-Path $root "stage/$name"
        foreach ($f in 'Install-GuildaOS.ps1', 'Guilda.Bundle.psm1', 'wheelhouse/guilda_cli-1.0.0-py3-none-any.whl', 'privsvc/GuildaPrivSvc.exe', 'shell/GuildaShell.exe') {
            $path = Join-Path $folder $f
            $null = New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force
            Set-Content -LiteralPath $path -Value "content of $f"
        }
        Set-Content -LiteralPath (Join-Path $folder 'wheelhouse/python-version.txt') -Value $Python -NoNewline
        [ordered]@{ schemaVersion = 1; name = 'GuildaOS'; version = $Version; gitCommit = 'abc1234'; signed = $false; components = $Components
            files = @(Get-GuildaBundleFileHash -Path $folder) } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $folder 'manifest.json')
        if ($Tamper) { & $Tamper $folder }
        $zip = Join-Path $root "$name.zip"
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [IO.Compression.ZipFile]::CreateFromDirectory($folder, $zip, [IO.Compression.CompressionLevel]::Fastest, $true)
        "$((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant())  $name.zip" | Set-Content -LiteralPath (Join-Path $root 'SHA256SUMS')
        $python = Join-Path $root 'python-3.14.2-amd64.exe'
        Set-Content -LiteralPath $python -Value 'python installer'
        [pscustomobject]@{ Zip = $zip; Python = $python; Root = $root }
    }

    function script:Set-TestUpdateManifest {
        param([hashtable]$Context, [object[]]$Updates)
        foreach ($u in $Updates) { $script:Payloads[$u.url] = "payload-$($u.kb)" }
        Write-UpdateManifest -Path $Context.UpdatesManifestPath -Updates $Updates
    }
}

AfterAll {
    if (Test-Path $env:GUILDA_LOG_DIR) { Remove-Item $env:GUILDA_LOG_DIR -Recurse -Force }
    Remove-Item Env:GUILDA_LOG_DIR -ErrorAction SilentlyContinue
}

Describe 'Get-GuildaBuildStage' {
    It 'lists the ten stages in order' {
        $s = @(Get-GuildaBuildStage -StagesRoot $StagesRoot)
        $s.Name | Should -Be @('01-verify', '02-extract', '03-mount', '04-updates', '05-debloat', '06-inject', '07-unattend', '08-cleanup', '09-export', '10-iso')
    }
}

Describe 'Get-GuildaUpdateManifest' {
    BeforeEach { $script:M = Join-Path $TestDrive "u-$([guid]::NewGuid()).json" }

    It 'accepts the manifest shipped in the repo' {
        (Get-GuildaUpdateManifest -Path (Join-Path $RepoRoot 'builder/manifests/updates.json')).schemaVersion | Should -Be 1
    }
    It 'accepts a checkpoint followed by its LCU and a .NET update' {
        Write-UpdateManifest -Path $M -Updates @((New-Update KB5043080 Checkpoint 10), (New-Update KB5072033 LCU 20), (New-Update KB5071111 DotNet 30))
        @((Get-GuildaUpdateManifest -Path $M).updates).Count | Should -Be 3
    }
    It 'rejects <case>' -ForEach @(
        @{ case = 'a non-HTTPS url'; patch = @{ url = 'http://catalog.s.download.windowsupdate.com/x.msu' }; err = '*HTTPS*' }
        @{ case = 'a url outside Microsoft Update'; patch = @{ url = 'https://evil.example.com/windows11.0-kb1-x64.msu' }; err = '*Microsoft Update*' }
        @{ case = 'a look-alike host'; patch = @{ url = 'https://windowsupdate.com.evil.example/x.msu' }; err = '*Microsoft Update*' }
        @{ case = 'a path in fileName'; patch = @{ fileName = '..\..\Windows\x.msu' }; err = '*fileName*' }
        @{ case = 'a bad sha256'; patch = @{ sha256 = 'abc' }; err = '*sha256*' }
        @{ case = 'an unknown kind'; patch = @{ kind = 'Driver' }; err = '*kind*' }
        @{ case = 'arm64'; patch = @{ arch = 'arm64' }; err = '*x64*' }
        @{ case = 'a bad kb'; patch = @{ kb = 'KB12' }; err = '*kb*' }
    ) {
        $u = New-Update KB5072033 LCU 20
        foreach ($k in $patch.Keys) { $u[$k] = $patch[$k] }
        Write-UpdateManifest -Path $M -Updates @($u)
        { Get-GuildaUpdateManifest -Path $M } | Should -Throw $err
    }
    It 'rejects a checkpoint without its LCU, or after it' {
        Write-UpdateManifest -Path $M -Updates @((New-Update KB5043080 Checkpoint 10))
        { Get-GuildaUpdateManifest -Path $M } | Should -Throw '*needs the LCU*'
        Write-UpdateManifest -Path $M -Updates @((New-Update KB5043080 Checkpoint 30), (New-Update KB5072033 LCU 20))
        { Get-GuildaUpdateManifest -Path $M } | Should -Throw '*lower order*'
    }
    It 'rejects two LCUs for the same version' {
        Write-UpdateManifest -Path $M -Updates @((New-Update KB5072033 LCU 20), (New-Update KB5072999 LCU 21))
        { Get-GuildaUpdateManifest -Path $M } | Should -Throw '*More than one LCU*'
    }
}

Describe 'Get-GuildaOscdimgArgument' {
    BeforeAll {
        $script:Media = Join-Path $TestDrive 'media'
        foreach ($f in 'boot/etfsboot.com', 'efi/microsoft/boot/efisys.bin', 'efi/microsoft/boot/efisys_noprompt.bin') {
            $p = Join-Path $Media $f; $null = New-Item -ItemType Directory -Path (Split-Path -Parent $p) -Force; Set-Content -LiteralPath $p -Value x
        }
    }
    It 'builds a hybrid BIOS + UEFI, UDF 1.02 command with the media''s own boot files' {
        $a = Get-GuildaOscdimgArgument -SourceDir $Media -IsoPath 'out.iso'
        $a[0..3] | Should -Be @('-m', '-o', '-u2', '-udfver102')
        $a | Should -Contain '-lGUILDAOS_W11'
        $boot = $a | Where-Object { $_ -like '-bootdata:*' }
        $boot | Should -BeLike '-bootdata:2#p0,e,b*etfsboot.com#pEF,e,b*efisys.bin'
        $a[-2] | Should -Be $Media
        $a[-1] | Should -Be 'out.iso'
    }
    It 'uses efisys_noprompt.bin with -NoPrompt' {
        (Get-GuildaOscdimgArgument -SourceDir $Media -IsoPath 'o.iso' -NoPrompt | Where-Object { $_ -like '-bootdata:*' }) | Should -BeLike '*efisys_noprompt.bin'
    }
    It 'fails when a boot file is missing' {
        { Get-GuildaOscdimgArgument -SourceDir (Join-Path $TestDrive 'empty') -IsoPath 'o.iso' } | Should -Throw '*Boot file not found*'
    }
    It 'rejects labels oscdimg would mangle' { { Get-GuildaOscdimgArgument -SourceDir $Media -IsoPath 'o.iso' -Label 'my label' } | Should -Throw }
}

Describe 'first-logon commands and the protected lists' {
    It 'with a bundle: PowerShell 7, Python, GuildaOS, then the profile, each logged and under 1024 characters' {
        $c = @(Get-GuildaFirstLogonCommand -ProfileName full -BundleComponent Runtime, PrivSvc, Shell, Terminal, Chat, ClaudeCode -PythonInstaller 'python-3.14.2-amd64.exe' -Member guilda)
        $c | Should -HaveCount 4
        $c[0] | Should -BeLike '*msiexec.exe /i "%ProgramData%\GuildaOS\setup\PowerShell-x64.msi" /quiet*'
        $c[1] | Should -BeLike '*"%ProgramData%\GuildaOS\setup\python-3.14.2-amd64.exe" /quiet InstallAllUsers=1 PrependPath=1 Include_test=0*python-install.log*'
        $c[2] | Should -BeLike "*pwsh.exe`" -NoProfile -Command `"& '%ProgramData%\GuildaOS\setup\bundle\Install-GuildaOS.ps1' -Component Runtime,PrivSvc,Shell,Terminal,Chat,ClaudeCode -Member 'guilda'*guildaos-install.log*"
        $c[3] | Should -BeLike '*Invoke-GuildaProvision.ps1" -Profile full -NoRestorePoint*firstlogon.log*'
        foreach ($x in $c) { $x.Length | Should -BeLessOrEqual 1024; $x | Should -Not -Match '[\r\n]' }
    }
    It 'with a bundle and no profile, installs GuildaOS only' {
        $c = @(Get-GuildaFirstLogonCommand -BundleComponent Runtime -PythonInstaller 'python-3.14.2-amd64.exe' -Member guilda)
        $c | Should -HaveCount 3
        $c[-1] | Should -BeLike '*Install-GuildaOS.ps1*'
    }
    It 'refuses <case>' -ForEach @(
        @{ case = 'nothing to run'; p = @{}; err = '*Nothing to run*' }
        @{ case = 'a bundle without a member'; p = @{ BundleComponent = 'Runtime' }; err = '*-Member*' }
        @{ case = 'a member with quotes'; p = @{ BundleComponent = 'Runtime'; Member = "a'b" }; err = '*' }
        @{ case = 'an unknown component'; p = @{ BundleComponent = 'Everything'; Member = 'guilda' }; err = '*' }
        @{ case = 'a strange installer name'; p = @{ BundleComponent = 'Runtime'; Member = 'guilda'; PythonInstaller = 'setup & calc.exe' }; err = '*' }
    ) { { Get-GuildaFirstLogonCommand @p } | Should -Throw $err }
    It 'installs PowerShell 7 from the injected MSI and then applies the profile, logging both' {
        $c = @(Get-GuildaFirstLogonCommand -ProfileName base)
        $c | Should -HaveCount 2
        $c[0] | Should -BeLike '*msiexec.exe /i "%ProgramData%\GuildaOS\setup\PowerShell-x64.msi" /quiet*'
        $c[1] | Should -BeLike '*pwsh.exe*Invoke-GuildaProvision.ps1" -Profile base -NoRestorePoint*firstlogon.log*'
        $c[1] | Should -Not -BeLike '*ExecutionPolicy*'
    }
    It 'puts the steps in one script, so each waits for the previous one, started by one command' {
        $text = Get-GuildaFirstLogonScript -ProfileName ask -BundleComponent Runtime -PythonInstaller 'python-3.14.2-amd64.exe' -Member guilda
        $text | Should -BeLike "@echo off`r`n*"
        $steps = @(Get-GuildaFirstLogonCommand -ProfileName ask -BundleComponent Runtime -PythonInstaller 'python-3.14.2-amd64.exe' -Member guilda)
        $pos = foreach ($s in $steps) { $text.IndexOf($s) }
        $pos | Should -Not -Contain -1
        ($pos | Sort-Object) | Should -Be $pos
        $steps[0] | Should -BeLike 'start "" /wait *'
        $steps[1] | Should -BeLike 'start "" /wait *'
        Get-GuildaFirstLogonRunner | Should -BeLike '*cmd.exe /c*%ProgramData%\GuildaOS\setup\firstlogon.cmd*firstlogon-steps.log*'
        (Get-GuildaFirstLogonRunner).Length | Should -BeLessOrEqual 1024
    }
    It 'rejects unsafe profile names' { { Get-GuildaFirstLogonCommand -ProfileName 'base & calc' } | Should -Throw }
    It 'with -ProfileName ask, checks the hardware and registers the profile menu instead of applying a profile' {
        $c = @(Get-GuildaFirstLogonCommand -ProfileName ask -BundleComponent Runtime -PythonInstaller 'python-3.14.2-amd64.exe' -Member guilda)
        $c | Should -HaveCount 4
        $c[3] | Should -BeLike '*pwsh.exe*-File "%ProgramData%\GuildaOS\layer\provisioning\Select-GuildaProfile.ps1" -Register*firstlogon.log*'
        $c[3] | Should -Not -BeLike '*Invoke-GuildaProvision*'
        Test-Path (Join-Path $RepoRoot 'provisioning/Select-GuildaProfile.ps1') | Should -BeTrue
    }
    It 'protects <_>' -ForEach @('Microsoft.WindowsStore', 'Microsoft.DesktopAppInstaller', 'Microsoft.SecHealthUI', 'Microsoft.VCLibs.140.00', 'Microsoft.WindowsAppRuntime.1.6', 'Microsoft.Windows.ShellExperienceHost') {
        Test-GuildaProtectedAppx -Name $_ | Should -BeTrue
    }
    It 'does not protect the base debloat list' {
        Import-Module (Join-Path $RepoRoot 'provisioning/modules/Guilda.Provision/Guilda.Provision.psm1')
        $def = Get-GuildaProfile -Name base -ProfilesRoot (Join-Path $RepoRoot 'provisioning/profiles')
        foreach ($s in $def.Settings | Where-Object Type -EQ 'AppxPackage') { Test-GuildaProtectedAppx -Name $s.Name | Should -BeFalse -Because $s.Name }
    }
    It 'protects Defender and Windows Update features' {
        Test-GuildaProtectedFeature -Name 'Windows-Defender-Default-Definitions' | Should -BeTrue
        Test-GuildaProtectedFeature -Name 'Recall' | Should -BeFalse
    }
}

Describe 'New-GuildaUnattendXml with FirstLogonCommand' {
    BeforeAll { Import-Module (Join-Path $RepoRoot 'provisioning/unattend/Guilda.Unattend.psm1') }
    It 'orders the GuildaOS commands first and the password change last' {
        $pw = ConvertTo-SecureString 'Corr3ct-Horse' -AsPlainText -Force
        [xml]$x = New-GuildaUnattendXml -UserName guilda -Password $pw -ForcePasswordChange -FirstLogonCommand 'cmd.exe /c echo one', 'cmd.exe /c echo two'
        $ns = [Xml.XmlNamespaceManager]::new($x.NameTable); $ns.AddNamespace('u', 'urn:schemas-microsoft-com:unattend')
        $cmds = @($x.SelectNodes('//u:FirstLogonCommands/u:SynchronousCommand', $ns))
        $cmds | Should -HaveCount 3
        $cmds[0].CommandLine | Should -Be 'cmd.exe /c echo one'
        $cmds[0].Order | Should -Be '1'
        $cmds[2].CommandLine | Should -BeLike 'net user "guilda" /logonpasswordchg:yes'
        $cmds[2].Order | Should -Be '3'
    }
    It 'rejects multi-line commands' {
        $pw = ConvertTo-SecureString 'Corr3ct-Horse' -AsPlainText -Force
        { New-GuildaUnattendXml -UserName guilda -Password $pw -FirstLogonCommand "a`r`nb" } | Should -Throw '*one non-empty line*'
    }
}

Describe 'Invoke-GuildaBuild (stages 01-10 with fake backends)' {
    BeforeEach { Initialize-FakeBuilder }

    It 'builds the ISO end to end' {
        $ctx = New-TestContext -WithUnattend
        Set-TestUpdateManifest -Context $ctx -Updates @((New-Update KB5043080 Checkpoint 10), (New-Update KB5072033 LCU 20), (New-Update KB5071111 DotNet 30))
        $r = Invoke-GuildaBuild -Context $ctx -StagesRoot $StagesRoot

        $r.status | Should -Be 'Succeeded'
        @($r.stages).Count | Should -Be 10
        # Edition 'Windows 11 Pro' is index 6; it is mounted, saved and then exported alone.
        $script:Calls | Should -Contain 'mount-wim:6'
        $script:Calls | Should -Contain 'dismount-save'
        $script:Calls | Should -Contain 'export:6'
        $script:Calls | Should -Not -Contain 'dismount-discard'
        $ctx.Mounted | Should -BeFalse

        # Updates: LCU then .NET; the checkpoint is not added by itself but sits next to the LCU.
        $script:Packages | Should -HaveCount 2
        Split-Path -Leaf $script:Packages[0] | Should -Be 'windows11.0-kb5072033-x64.msu'
        Split-Path -Leaf $script:Packages[1] | Should -Be 'windows11.0-kb5071111-x64.msu'
        Join-Path (Split-Path -Parent $script:Packages[0]) 'windows11.0-kb5043080-x64.msu' | Should -Exist

        # Debloat: base profile apps removed; Store and winget never.
        $script:RemovedAppx | Should -Contain 'Microsoft.BingNews_1.0.0.0_neutral__8wekyb3d8bbwe'
        $script:RemovedAppx | Should -Contain 'Microsoft.Copilot_1.0.0.0_neutral__8wekyb3d8bbwe'
        ($script:RemovedAppx | Where-Object { $_ -like 'Microsoft.WindowsStore*' -or $_ -like 'Microsoft.DesktopAppInstaller*' }) | Should -BeNullOrEmpty
        $script:Calls | Should -Contain 'disable:Recall'
        $script:Calls | Should -Contain 'cleanup'

        # Layer injected into %ProgramData%\GuildaOS of the image.
        Join-Path $ctx.MountDir 'ProgramData/GuildaOS/setup/PowerShell-x64.msi' | Should -Exist
        (Get-Content (Join-Path $ctx.MountDir 'ProgramData/GuildaOS/layer/build.json') -Raw | ConvertFrom-Json).gitCommit | Should -Be 'abc1234'
        $script:Calls | Should -Contain "copy:$(Join-Path $RepoRoot 'provisioning')"

        # autounattend.xml runs setup\firstlogon.cmd, which applies the first-logon profile.
        $un = Get-Content (Join-Path $ctx.ExtractDir 'autounattend.xml') -Raw
        $un | Should -Match 'setup\\firstlogon.cmd'
        Get-Content -Raw (Join-Path $ctx.MountDir 'ProgramData/GuildaOS/setup/firstlogon.cmd') | Should -Match 'Invoke-GuildaProvision.ps1" -Profile base'
        $un | Should -Match '<Value>Windows 11 Pro</Value>'

        # ISO and its hash.
        $ctx.OutputIso | Should -Exist
        "$($ctx.OutputIso).sha256" | Should -Exist
        (Get-Content "$($ctx.OutputIso).sha256") | Should -BeLike "$($ctx.OutputSha256)  GuildaOS-26H2-test-1.iso"
        ($script:OscdimgArgs | Where-Object { $_ -like '-bootdata:*' }) | Should -BeLike '*efisys_noprompt.bin'

        # Reports: build.json, and context.json without the password.
        (Get-Content (Join-Path $ctx.WorkDir 'build.json') -Raw | ConvertFrom-Json).status | Should -Be 'Succeeded'
        $saved = Get-Content (Join-Path $ctx.WorkDir 'context.json') -Raw
        $saved | Should -Not -Match 'Corr3ct|"Password"|"Unattend"'
        ($saved | ConvertFrom-Json).ImageIndex | Should -Be 1
    }

    It 'skips updates when the manifest has none for this version and the unattend file when not asked' {
        $ctx = New-TestContext
        Set-TestUpdateManifest -Context $ctx -Updates @((New-Update KB5072033 LCU 20 -Version '25H2'))
        $r = Invoke-GuildaBuild -Context $ctx -StagesRoot $StagesRoot
        ($r.stages | Where-Object { $_.stage -eq '04-updates' }).status | Should -Be 'Skipped'
        ($r.stages | Where-Object { $_.stage -eq '07-unattend' }).status | Should -Be 'Skipped'
        Join-Path $ctx.ExtractDir 'autounattend.xml' | Should -Not -Exist
        $script:Packages | Should -HaveCount 0
    }

    It 'checks local packages, copies them into layer\local and records them in build.json' {
        $ctx = New-TestContext
        $pkgRoot = Join-Path $TestDrive "local-$([guid]::NewGuid())"
        $pkg = Join-Path $pkgRoot 'Guilda.Local.MyTools'
        $null = New-Item -ItemType Directory -Path (Join-Path $pkg 'files') -Force
        "@{ Name = 'Guilda.Local.MyTools'; Version = '1.2.0'; Description = 'Test'; Settings = @(@{ Id = 'local.mytools.note'; Type = 'File'; Description = 'A note'; Source = 'files/note.txt'; Destination = '{GuildaData}\local\note.txt' }) }" |
            Set-Content -LiteralPath (Join-Path $pkg 'package.psd1')
        'note' | Set-Content -LiteralPath (Join-Path $pkg 'files/note.txt')
        $ctx.LocalPackagesPath = $pkgRoot

        $r = Invoke-GuildaBuild -Context $ctx -StagesRoot $StagesRoot -To 6
        $inject = $r.stages | Where-Object { $_.stage -eq '06-inject' }
        $inject.status | Should -Be 'Done'
        $inject.message | Should -BeLike '*1 local package(s)*'
        $script:Calls | Should -Contain "copy:$pkg"
        $built = Get-Content (Join-Path $ctx.MountDir 'ProgramData/GuildaOS/layer/build.json') -Raw | ConvertFrom-Json
        @($built.localPackages) | Should -HaveCount 1
        $built.localPackages[0].name | Should -Be 'Guilda.Local.MyTools'
        $built.localPackages[0].version | Should -Be '1.2.0'
        @($built.localPackages[0].files.path) | Should -Contain 'files/note.txt'
        @($built.localPackages[0].files.sha256) | ForEach-Object { $_ | Should -Match '^[0-9a-f]{64}$' }
    }

    It 'stops the build when a local package is not valid' {
        $ctx = New-TestContext
        $pkgRoot = Join-Path $TestDrive "local-$([guid]::NewGuid())"
        $pkg = Join-Path $pkgRoot 'Guilda.Local.Bad'
        $null = New-Item -ItemType Directory -Path $pkg -Force
        "@{ Name = 'Guilda.Local.Bad'; Version = '1.0.0'; Description = 'Test'; Settings = @() }" | Set-Content -LiteralPath (Join-Path $pkg 'package.psd1')
        "Invoke-Expression 'bcdedit /set x'" | Set-Content -LiteralPath (Join-Path $pkg 'Guilda.Local.Bad.psm1')
        $ctx.LocalPackagesPath = $pkgRoot

        { Invoke-GuildaBuild -Context $ctx -StagesRoot $StagesRoot -To 6 } | Should -Throw '*Guilda.Local.Bad is not valid*forbidden-command: Invoke-Expression*'
        $script:Calls | Should -Not -Contain "copy:$pkg"
        $script:Calls | Should -Contain 'dismount-discard'
    }

    It 'exports an install.esd to install.wim before mounting' {
        Initialize-FakeBuilder -Esd
        $ctx = New-TestContext
        $null = Invoke-GuildaBuild -Context $ctx -StagesRoot $StagesRoot -To 3
        $script:Calls | Should -Contain 'export:6'
        $script:Calls | Should -Contain 'mount-wim:1'
        Join-Path $ctx.ExtractDir 'sources/install.esd' | Should -Not -Exist
        Join-Path $ctx.ExtractDir 'sources/install.wim' | Should -Exist
    }

    It 'discards the mounted image when a later stage fails' {
        $ctx = New-TestContext
        Set-TestUpdateManifest -Context $ctx -Updates @((New-Update KB5072033 LCU 20))
        Mock -ModuleName Guilda.Builder Add-GuildaImagePackage { throw 'DISM error 0x800f081f' }
        { Invoke-GuildaBuild -Context $ctx -StagesRoot $StagesRoot } | Should -Throw '*0x800f081f*'
        $script:Calls | Should -Contain 'dismount-discard'
        $script:Calls | Should -Not -Contain 'dismount-save'
        $ctx.Mounted | Should -BeFalse
        $report = Get-Content (Join-Path $ctx.WorkDir 'build.json') -Raw | ConvertFrom-Json
        $report.status | Should -Be 'Failed'
        ($report.stages | Where-Object stage -EQ '04-updates').status | Should -Be 'Failed'
    }

    It 'refuses an update whose hash does not match, and deletes it' {
        $ctx = New-TestContext
        $u = New-Update KB5072033 LCU 20
        Set-TestUpdateManifest -Context $ctx -Updates @($u)
        $script:Payloads[$u.url] = 'tampered'
        { Invoke-GuildaBuild -Context $ctx -StagesRoot $StagesRoot } | Should -Throw '*SHA-256 mismatch*'
        Get-ChildItem -LiteralPath $ctx.UpdatesDir -Recurse -File | Should -BeNullOrEmpty
        $script:Calls | Should -Contain 'dismount-discard'
    }

    It 'refuses an update without a Microsoft signature' {
        $ctx = New-TestContext
        Set-TestUpdateManifest -Context $ctx -Updates @((New-Update KB5072033 LCU 20))
        Mock -ModuleName Guilda.Builder Test-GuildaMicrosoftSignature { $Path -notlike '*.msu' }
        { Invoke-GuildaBuild -Context $ctx -StagesRoot $StagesRoot } | Should -Throw '*Microsoft signature*'
    }

    It 'reuses a cached update instead of downloading it again' {
        $ctx = New-TestContext
        $u = New-Update KB5072033 LCU 20
        Set-TestUpdateManifest -Context $ctx -Updates @($u)
        $cached = Join-Path $ctx.UpdatesDir "26H2/lcu/$($u.fileName)"
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $cached) -Force
        [IO.File]::WriteAllText($cached, "payload-$($u.kb)")
        $null = Invoke-GuildaBuild -Context $ctx -StagesRoot $StagesRoot
        $script:Calls | Where-Object { $_ -like 'download:*' } | Should -BeNullOrEmpty
        $script:Packages | Should -HaveCount 1
    }

    It 'stops before writing anything when <case>' -ForEach @(
        @{ case = 'not elevated'; mock = 'Test-GuildaIsAdministrator'; body = { $false }; err = '*elevated*' }
        @{ case = 'the disk is nearly full'; mock = 'Get-GuildaFreeSpaceGB'; body = { 12 }; err = '*at least 40 GB*' }
        @{ case = 'the ADK is missing'; mock = 'Find-GuildaOscdimg'; body = { $null }; err = '*Deployment Tools*' }
        @{ case = 'the ISO hash is wrong'; mock = 'Assert-GuildaIsoHash'; body = { throw 'ISO hash mismatch' }; err = '*hash mismatch*' }
        @{ case = 'the PowerShell MSI is not signed by Microsoft'; mock = 'Test-GuildaMicrosoftSignature'; body = { $false }; err = '*not signed by Microsoft*' }
    ) {
        Mock -ModuleName Guilda.Builder $mock $body
        $ctx = New-TestContext
        { Invoke-GuildaBuild -Context $ctx -StagesRoot $StagesRoot } | Should -Throw $err
        $script:Calls | Should -Not -Contain 'mount-iso'
    }

    It 'requires the PowerShell MSI for a first-logon profile, but not without one' {
        $ctx = New-TestContext
        $ctx.PowerShellMsiPath = $null
        { Invoke-GuildaBuild -Context $ctx -StagesRoot $StagesRoot -To 1 } | Should -Throw '*PowerShell 7 x64 MSI*'
        $ctx2 = New-TestContext -FirstLogonProfile ''
        $ctx2.PowerShellMsiPath = $null
        (Invoke-GuildaBuild -Context $ctx2 -StagesRoot $StagesRoot -To 1).status | Should -Be 'Succeeded'
    }

    It 'fails clearly when the edition is not in the ISO' {
        $ctx = New-TestContext
        $ctx.ImageName = 'Windows 11 Enterprise'
        { Invoke-GuildaBuild -Context $ctx -StagesRoot $StagesRoot -To 2 } | Should -Throw '*Available: Windows 11 Home; Windows 11 Pro*'
    }

    It 'refuses to reuse a work directory that is not empty' {
        $ctx = New-TestContext
        $null = New-Item -ItemType Directory -Path $ctx.ExtractDir -Force
        Set-Content -LiteralPath (Join-Path $ctx.ExtractDir 'old.txt') -Value x
        { Invoke-GuildaBuild -Context $ctx -StagesRoot $StagesRoot -To 2 } | Should -Throw '*not empty*'
    }
}

Describe 'Release bundle helpers' {
    It 'reads the Python version from a python.org installer name: <name>' -ForEach @(
        @{ name = 'python-3.14.2-amd64.exe'; v = '3.14' }
        @{ name = 'python-3.15.10-amd64.exe'; v = '3.15' }
        @{ name = 'python-3.14.0rc1-amd64.exe'; v = $null }
        @{ name = 'python-3.14.2-arm64.exe'; v = $null }
        @{ name = 'python-3.14.2.exe'; v = $null }
        @{ name = 'Python-3.14.2-amd64.exe'; v = $null }
    ) { Get-GuildaPythonInstallerVersion -FileName $name | Should -Be $v }
    It 'finds a file in SHA256SUMS (both separators), and nothing for another name' {
        $p = Join-Path $TestDrive 'SHA256SUMS'
        "$('A' * 64)  GuildaOS-1.0.0-win-x64.zip`n$('b' * 64) *other.zip" | Set-Content -LiteralPath $p
        Get-GuildaSha256SumsEntry -Path $p -FileName 'GuildaOS-1.0.0-win-x64.zip' | Should -Be ('a' * 64)
        Get-GuildaSha256SumsEntry -Path $p -FileName 'other.zip' | Should -Be ('b' * 64)
        Get-GuildaSha256SumsEntry -Path $p -FileName 'GuildaOS' | Should -BeNullOrEmpty
    }
    It 'unpacks a release zip to its bundle folder' {
        $b = New-TestBundle
        $dir = Expand-GuildaReleaseBundle -ZipPath $b.Zip -Destination (Join-Path $b.Root 'out') -Confirm:$false
        Join-Path $dir 'manifest.json' | Should -Exist
        Split-Path -Leaf $dir | Should -BeLike 'GuildaOS-*-win-x64'
    }
    It 'refuses a zip entry that escapes the destination' {
        $zip = Join-Path $TestDrive 'slip.zip'
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $z = [IO.Compression.ZipFile]::Open($zip, [IO.Compression.ZipArchiveMode]::Create)
        try { $e = $z.CreateEntry('../evil.txt'); $w = [IO.StreamWriter]::new($e.Open()); $w.Write('x'); $w.Dispose() } finally { $z.Dispose() }
        { Expand-GuildaReleaseBundle -ZipPath $zip -Destination (Join-Path $TestDrive 'slip-out') -Confirm:$false } | Should -Throw '*outside the destination*'
        Join-Path $TestDrive 'evil.txt' | Should -Not -Exist
    }
}

Describe 'Final ISO in one command (New-GuildaFinalIso.ps1 helpers)' {
    It 'reads owner/repo from <url>' -ForEach @(
        @{ url = 'https://github.com/acme/GuildaPC.git'; want = 'acme/GuildaPC' }
        @{ url = 'https://github.com/acme/GuildaPC'; want = 'acme/GuildaPC' }
        @{ url = 'git@github.com:acme/guilda.pc.git'; want = 'acme/guilda.pc' }
        @{ url = 'ssh://git@github.com/acme/GuildaPC.git'; want = 'acme/GuildaPC' }
        @{ url = 'https://gitlab.com/acme/GuildaPC.git'; want = $null }
        @{ url = 'https://github.com/acme/GuildaPC/../x'; want = $null }
        @{ url = ''; want = $null }
    ) { Get-GuildaGitHubRepository -RemoteUrl $url | Should -Be $want }

    It 'builds the official download URLs' {
        $d = Get-GuildaFinalIsoDownload -PowerShellVersion 7.6.11 -PythonVersion 3.14.11
        ($d | Where-Object Name -EQ PowerShell).Url | Should -Be 'https://github.com/PowerShell/PowerShell/releases/download/v7.6.11/PowerShell-7.6.11-win-x64.msi'
        ($d | Where-Object Name -EQ Python).Url | Should -Be 'https://www.python.org/ftp/python/3.14.11/python-3.14.11-amd64.exe'
        Get-GuildaPythonInstallerVersion -FileName ($d | Where-Object Name -EQ Python).FileName | Should -Be '3.14'
    }
    It 'refuses odd versions' {
        { Get-GuildaFinalIsoDownload -PowerShellVersion '7.6' -PythonVersion 3.14.11 } | Should -Throw
        { Get-GuildaFinalIsoDownload -PowerShellVersion 7.6.11 -PythonVersion '3.14.0rc1' } | Should -Throw
    }

    It 'a VM ISO wipes disk 0 unattended; a PC ISO lets Setup ask' {
        $common = @{ IsoPath = 'w.iso'; ExpectedSha256 = ('a' * 64); ImageName = 'Windows 11 Pro'; UnattendUserName = 'guilda'
            PowerShellMsiPath = 'p.msi'; ReleaseBundlePath = 'g.zip'; PythonInstallerPath = 'python-3.14.11-amd64.exe' }
        $vm = Get-GuildaFinalIsoParameter -Target VM @common
        $vm.DiskMode | Should -Be 'WipeDisk0'
        $vm.ConfirmWipeDisk0 | Should -BeTrue
        $vm.NoBootPrompt | Should -BeTrue
        $vm.FirstLogonProfile | Should -Be 'ask'
        (Get-GuildaFinalIsoParameter -Target VM @common -ProfileName standard).FirstLogonProfile | Should -Be 'standard'
        { Get-GuildaFinalIsoParameter -Target VM @common -ProfileName pentest } | Should -Throw
        $vm.BundleComponent | Should -Be @('Runtime', 'PrivSvc', 'Shell', 'Terminal', 'Chat', 'ClaudeCode')
        $vm.BuildId | Should -Match '^final-vm-\d{8}-\d{4}$'
        $pc = Get-GuildaFinalIsoParameter -Target PC @common
        $pc.DiskMode | Should -Be 'Interactive'
        $pc.ContainsKey('ConfirmWipeDisk0') | Should -BeFalse
        $pc.ContainsKey('NoBootPrompt') | Should -BeFalse
    }
    It 'passes only parameters New-GuildaIso.ps1 has' {
        $known = (Get-Command (Join-Path $RepoRoot 'builder/New-GuildaIso.ps1')).Parameters.Keys
        $p = Get-GuildaFinalIsoParameter -Target VM -IsoPath x -ExpectedSha256 ('a' * 64) -ImageName 'Windows 11 Pro' -UnattendUserName g `
            -PowerShellMsiPath m -ReleaseBundlePath z -PythonInstallerPath py
        foreach ($k in $p.Keys) { $known | Should -Contain $k }
    }
    It 'the script parses and its defaults are valid' {
        $cmd = Get-Command (Join-Path $RepoRoot 'builder/New-GuildaFinalIso.ps1')
        $cmd.Parameters.Keys | Should -Contain 'RunId'
        $cmd.Parameters['ProfileName'].Aliases | Should -Contain 'Profile'
        foreach ($p in $cmd.Parameters['ProfileName'].Attributes.Where({ $_ -is [ValidateSet] }).ValidValues) {
            if ($p -ne 'ask') { Test-Path (Join-Path $RepoRoot "provisioning/profiles/$p.psd1") | Should -BeTrue -Because $p }
        }
        $null = Get-GuildaFinalIsoDownload -PowerShellVersion '7.6.11' -PythonVersion '3.14.11'
    }
}

Describe 'Invoke-GuildaBuild with a release bundle (ADR-0021)' {
    BeforeEach { Initialize-FakeBuilder }

    It 'checks the bundle, injects it with the Python installer and installs it at the first sign-in' {
        $b = New-TestBundle
        $ctx = New-TestContext -WithUnattend -FirstLogonProfile full
        $ctx.ReleaseBundlePath = $b.Zip; $ctx.PythonInstallerPath = $b.Python
        $ctx.BundleComponents = 'Runtime,PrivSvc,Shell,Terminal,Chat,ClaudeCode'
        $r = Invoke-GuildaBuild -Context $ctx -StagesRoot $StagesRoot

        $r.status | Should -Be 'Succeeded'
        ($r.stages | Where-Object stage -EQ '01-verify').message | Should -BeLike '*GuildaOS * bundle verified*'
        $ctx.BundleComponents | Should -Be 'Layer,Runtime,PrivSvc,Shell,Terminal,Chat,ClaudeCode'
        $script:Calls | Should -Contain "copy:$($ctx.BundleDir)"
        Join-Path $ctx.MountDir 'ProgramData/GuildaOS/setup/python-3.14.2-amd64.exe' | Should -Exist
        Join-Path $ctx.MountDir 'ProgramData/GuildaOS/setup/PowerShell-x64.msi' | Should -Exist
        $built = Get-Content (Join-Path $ctx.MountDir 'ProgramData/GuildaOS/layer/build.json') -Raw | ConvertFrom-Json
        $built.bundle.version | Should -Be (Get-Content -Raw (Join-Path $RepoRoot 'VERSION')).Trim()
        $built.bundle.sha256 | Should -Be (Get-FileHash -LiteralPath $b.Zip -Algorithm SHA256).Hash.ToLowerInvariant()
        $built.bundle.pythonInstaller | Should -Be 'python-3.14.2-amd64.exe'

        [xml]$x = Get-Content (Join-Path $ctx.ExtractDir 'autounattend.xml') -Raw
        $ns = [Xml.XmlNamespaceManager]::new($x.NameTable); $ns.AddNamespace('u', 'urn:schemas-microsoft-com:unattend')
        $commands = @($x.SelectNodes('//u:FirstLogonCommands/u:SynchronousCommand/u:CommandLine', $ns) | ForEach-Object InnerText)
        @($commands | Where-Object { $_ -like '*GuildaOS*' }) | Should -Be @(Get-GuildaFirstLogonRunner)
        $script = Get-Content -Raw (Join-Path $ctx.MountDir 'ProgramData/GuildaOS/setup/firstlogon.cmd')
        $script | Should -Match "`r`n"
        $lines = @($script -split "`r`n" | Where-Object { $_ -and $_ -notmatch '^(@echo|rem |echo )' })
        $lines | Should -HaveCount 4
        $lines[0] | Should -BeLike 'start "" /wait msiexec.exe*'
        $lines[1] | Should -BeLike 'start "" /wait "*python-3.14.2-amd64.exe" /quiet InstallAllUsers=1*'
        $lines[2] | Should -BeLike "*Install-GuildaOS.ps1' -Component Layer,Runtime,PrivSvc,Shell,Terminal,Chat,ClaudeCode -Member 'guilda'*"
        $lines[3] | Should -BeLike '*-Profile full*'

        # Resume keeps what stage 06 and 07 need.
        $saved = Get-Content (Join-Path $ctx.WorkDir 'context.json') -Raw | ConvertFrom-Json
        $saved.BundleDir | Should -Be $ctx.BundleDir
        $saved.BundleComponents | Should -Be $ctx.BundleComponents
    }

    It 'without Runtime, needs no Python installer' {
        $b = New-TestBundle
        $ctx = New-TestContext -WithUnattend -FirstLogonProfile ''
        $ctx.ReleaseBundlePath = $b.Zip; $ctx.BundleComponents = 'Layer,PrivSvc'
        (Invoke-GuildaBuild -Context $ctx -StagesRoot $StagesRoot).status | Should -Be 'Succeeded'
        Get-ChildItem (Join-Path $ctx.MountDir 'ProgramData/GuildaOS/setup') -Filter 'python-*' | Should -BeNullOrEmpty
    }

    It 'stops at stage 01, before mounting anything, when <case>' -ForEach @(
        @{ case = 'the zip does not match SHA256SUMS'; setup = { Add-Content -LiteralPath $args[0].Zip -Value 'x' }; err = '*SHA-256 mismatch*' }
        @{ case = 'SHA256SUMS is missing'; setup = { Remove-Item (Join-Path $args[0].Root 'SHA256SUMS') }; err = '*No SHA256SUMS*' }
        @{ case = 'the given SHA-256 does not match'; setup = { $args[1].ReleaseBundleSha256 = 'c' * 64 }; err = '*SHA-256 mismatch*' }
        @{ case = 'the Python installer is missing'; setup = { $args[1].PythonInstallerPath = $null }; err = '*-PythonInstallerPath*' }
        @{ case = 'the Python installer is not signed by the PSF'; setup = { Mock -ModuleName Guilda.Builder Test-GuildaPublisherSignature { $false } }; err = '*Python Software Foundation*' }
        @{ case = 'the Python installer is another version'; setup = {
                $other = Join-Path $args[0].Root 'python-3.13.9-amd64.exe'; Set-Content -LiteralPath $other -Value x; $args[1].PythonInstallerPath = $other }; err = '*built for Python 3.14, but the installer is Python 3.13*' }
        @{ case = 'a component is not in the bundle'; setup = { $args[1].BundleComponents = 'Runtime,ClaudeCode,Chat'; $args[1].ReleaseBundlePath = (New-TestBundle -Components 'Layer', 'Wheelhouse').Zip }; err = '*no Chat component*' }
    ) {
        $b = New-TestBundle
        $ctx = New-TestContext -WithUnattend
        $ctx.ReleaseBundlePath = $b.Zip; $ctx.PythonInstallerPath = $b.Python; $ctx.BundleComponents = 'Runtime,Chat'
        & $setup $b $ctx
        { Invoke-GuildaBuild -Context $ctx -StagesRoot $StagesRoot } | Should -Throw $err
        $script:Calls | Should -Not -Contain 'mount-iso'
    }

    It 'refuses a bundle whose files do not match its manifest' {
        $b = New-TestBundle -Tamper { param($f) Set-Content -LiteralPath (Join-Path $f 'shell/GuildaShell.exe') -Value 'patched' }
        $ctx = New-TestContext -WithUnattend
        $ctx.ReleaseBundlePath = $b.Zip; $ctx.PythonInstallerPath = $b.Python; $ctx.BundleComponents = 'Runtime'
        { Invoke-GuildaBuild -Context $ctx -StagesRoot $StagesRoot } | Should -Throw '*Changed: shell/GuildaShell.exe*'
    }

    It 'refuses a bundle of another version than this checkout' {
        $b = New-TestBundle -Version '0.9.0'
        $ctx = New-TestContext -WithUnattend
        $ctx.ReleaseBundlePath = $b.Zip; $ctx.PythonInstallerPath = $b.Python; $ctx.BundleComponents = 'Runtime'
        { Invoke-GuildaBuild -Context $ctx -StagesRoot $StagesRoot } | Should -Throw '*bundle is GuildaOS 0.9.0*Check out the tag v0.9.0*'
    }

    It 'checks the bundle again at stage 06' {
        $b = New-TestBundle
        $ctx = New-TestContext
        $ctx.ReleaseBundlePath = $b.Zip; $ctx.PythonInstallerPath = $b.Python; $ctx.BundleComponents = 'Runtime'
        $null = Invoke-GuildaBuild -Context $ctx -StagesRoot $StagesRoot -To 5
        Add-Content -LiteralPath (Join-Path $ctx.BundleDir 'Install-GuildaOS.ps1') -Value 'Write-Host planted'
        { Invoke-GuildaBuild -Context $ctx -StagesRoot $StagesRoot -From 6 -To 6 } | Should -Throw '*changed since stage 01*Changed: Install-GuildaOS.ps1*'
    }
}

Describe 'Microsoft signer check' {
    # Real Authenticode needs Windows; the trust decision itself is pure and is tested here with
    # self-signed certificates built on the fly.
    BeforeAll {
        function script:New-TestCertificate {
            param([string]$Subject, [Security.Cryptography.X509Certificates.X509Certificate2]$Issuer)
            $key = [Security.Cryptography.RSA]::Create(2048)
            $req = [Security.Cryptography.X509Certificates.CertificateRequest]::new($Subject, $key,
                [Security.Cryptography.HashAlgorithmName]::SHA256, [Security.Cryptography.RSASignaturePadding]::Pkcs1)
            # A leaf must expire before its CA: give the CA two years and the leaf six months.
            $now = [DateTimeOffset]::UtcNow
            if ($Issuer) { $from = $now.AddDays(-1); $to = $now.AddMonths(6) } else { $from = $now.AddDays(-2); $to = $now.AddYears(2) }
            if ($Issuer) {
                $serial = [byte[]](1..8)
                $req.Create($Issuer, $from, $to, $serial)   # the leaf never signs, so no private key
            } else {
                $req.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]::new($true, $false, 0, $true))
                $req.CreateSelfSigned($from, $to)
            }
        }
        $script:Root2011 = '8F43288AD272F3103B6FB1428485EA3014C0BCFE'
        $script:Ca = New-TestCertificate -Subject 'CN=Test Root, O=Microsoft Corporation'
        $script:MsLeaf = New-TestCertificate -Subject 'CN=Microsoft Corporation, O=Microsoft Corporation, L=Redmond, S=Washington, C=US' -Issuer $Ca
    }

    It 'reads the organisation from the parsed subject' {
        Get-GuildaCertificateOrganization -Certificate $MsLeaf | Should -BeExactly 'Microsoft Corporation'
        $quoted = New-TestCertificate -Subject 'CN=x, O="Microsoft Corporation, Evil Ltd"' -Issuer $Ca
        Get-GuildaCertificateOrganization -Certificate $quoted | Should -BeExactly 'Microsoft Corporation, Evil Ltd'
        $none = New-TestCertificate -Subject 'CN=no organisation' -Issuer $Ca
        Get-GuildaCertificateOrganization -Certificate $none | Should -BeNullOrEmpty
    }

    It 'accepts Microsoft Corporation chained to a pinned Microsoft root' {
        Test-GuildaMicrosoftSigner -Certificate $MsLeaf -ChainThumbprint @($MsLeaf.Thumbprint, 'AAAA', $Root2011) | Should -BeTrue
        Test-GuildaMicrosoftSigner -Certificate $MsLeaf -ChainThumbprint @($MsLeaf.Thumbprint, '3b1efd3a66ea28b16697394703a72ca340a05bd5') | Should -BeTrue
    }

    It 'refuses <case>' -ForEach @(
        @{ case = 'a chain that ends in another root'; subject = $null; chain = { @($MsLeaf.Thumbprint, $Ca.Thumbprint) } }
        @{ case = 'a chain that could not be built past the leaf'; subject = $null; chain = { @($Root2011) } }
        @{ case = 'an empty chain'; subject = $null; chain = { @() } }
        @{ case = 'an organisation that only starts with Microsoft Corporation'; subject = 'CN=x, O=Microsoft Corporation Evil'; chain = { @('AAAA', $Root2011) } }
        @{ case = 'an organisation that only contains it'; subject = 'CN=x, O="Microsoft Corporation, Evil Ltd"'; chain = { @('AAAA', $Root2011) } }
        @{ case = 'the right name in CN only'; subject = 'CN=Microsoft Corporation, O=Someone Else'; chain = { @('AAAA', $Root2011) } }
        @{ case = 'a different letter case'; subject = 'CN=x, O=microsoft corporation'; chain = { @('AAAA', $Root2011) } }
    ) {
        $cert = if ($subject) { New-TestCertificate -Subject $subject -Issuer $Ca } else { $MsLeaf }
        Test-GuildaMicrosoftSigner -Certificate $cert -ChainThumbprint @(& $chain) | Should -BeFalse
    }

    It 'lists the chain leaf first' {
        $chain = Get-GuildaCertificateChain -Certificate $MsLeaf
        $chain[0] | Should -Be $MsLeaf.Thumbprint.ToUpperInvariant()
    }
}
