# SPDX-License-Identifier: GPL-3.0-or-later
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.6.0' }

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
    Import-Module (Join-Path $RepoRoot 'provisioning/explorer/Guilda.ExplorerMenu.psm1') -Force
    $script:Template = Get-Content -Raw -LiteralPath (Join-Path $RepoRoot 'src/guilda-ui/explorer/package/AppxManifest.xml')
}

Describe 'Explorer menu package manifest' {
    It 'fills the publisher and a four-part version' {
        $xml = [xml](New-GuildaExplorerMenuManifest -Template $Template -Publisher (Get-GuildaTestCertSubject) -Version '0.8.0')
        $xml.Package.Identity.Publisher | Should -Be 'CN=GuildaOS Test Signing (VM only)'
        $xml.Package.Identity.Version | Should -Be '0.8.0.0'
        $xml.Package.Identity.Name | Should -Be (Get-GuildaExplorerMenuPackageName)
    }

    It 'registers the class of the DLL for files and folders, as a surrogate server' {
        $text = New-GuildaExplorerMenuManifest -Template $Template -Publisher 'CN=Test' -Version '1.2.3.4'
        $clsid = "{$(Get-GuildaExplorerMenuClsid)}"
        ([regex]::Matches($text, [regex]::Escape($clsid))).Count | Should -Be 3
        $text | Should -Match 'SurrogateServer'
        $text | Should -Match 'Path="guilda_explorer.dll"'
        $text | Should -Match 'Type="Directory"'
        $text | Should -Match 'AppListEntry="none"'
        $text | Should -Match '<uap10:AllowExternalContent>true</uap10:AllowExternalContent>'
    }

    It 'names only files the package and the install folder carry' {
        $xml = [xml](New-GuildaExplorerMenuManifest -Template $Template -Publisher 'CN=Test' -Version '1.0')
        $assets = @($xml.Package.Properties.Logo, $xml.Package.Applications.Application.VisualElements.Square150x150Logo,
            $xml.Package.Applications.Application.VisualElements.Square44x44Logo)
        foreach ($asset in $assets) {
            Test-Path -LiteralPath (Join-Path $RepoRoot 'src/guilda-ui/explorer/package' ($asset -replace '\\', '/')) | Should -BeTrue
        }
        $xml.Package.Applications.Application.Executable | Should -BeIn (Get-GuildaExplorerMenuRequiredFile)
    }

    It 'refuses a publisher that is not a plain subject' -ForEach @('GuildaOS', 'CN=a<b', 'CN=a"b', 'CN=a&b') {
        { New-GuildaExplorerMenuManifest -Template $Template -Publisher $_ -Version '1.0' } | Should -Throw
    }

    It 'refuses a template without the class or with unknown placeholders' {
        { New-GuildaExplorerMenuManifest -Template '<Package />' -Publisher 'CN=T' -Version '1.0' } | Should -Throw '*does not register*'
        $extra = $Template.Replace('</Package>', '<!-- {{OTHER}} --></Package>')
        { New-GuildaExplorerMenuManifest -Template $extra -Publisher 'CN=T' -Version '1.0' } | Should -Throw '*placeholder*'
    }
}

Describe 'Package version' {
    It 'pads to four parts' -ForEach @(
        @{ In = '0.8'; Out = '0.8.0.0' }, @{ In = '0.8.0'; Out = '0.8.0.0' }, @{ In = '1.2.3.4'; Out = '1.2.3.4' }, @{ In = '1.0.0-rc.1'; Out = '1.0.0.0' }
    ) {
        ConvertTo-GuildaPackageVersion -Version $In | Should -Be $Out
    }

    It 'refuses what is not a package version' -ForEach @('1', '1.2.3.4.5', 'v1.0', '1.70000') {
        { ConvertTo-GuildaPackageVersion -Version $_ } | Should -Throw
    }
}

Describe 'Test VM guard' {
    It 'recognises test VMs' -ForEach @(
        @{ M = 'Microsoft Corporation'; Mo = 'Virtual Machine' }, @{ M = 'QEMU'; Mo = 'Standard PC (Q35 + ICH9, 2009)' },
        @{ M = 'VMware, Inc.'; Mo = 'VMware20,1' }, @{ M = 'innotek GmbH'; Mo = 'VirtualBox' }
    ) {
        Test-GuildaVirtualMachine -Manufacturer $M -Model $Mo | Should -BeTrue
    }

    It 'refuses physical PCs' -ForEach @(
        @{ M = 'Microsoft Corporation'; Mo = 'Surface Laptop 7' }, @{ M = 'LENOVO'; Mo = '21KC0005SP' },
        @{ M = 'Dell Inc.'; Mo = 'XPS 13 9350' }, @{ M = ''; Mo = '' }
    ) {
        Test-GuildaVirtualMachine -Manufacturer $M -Model $Mo | Should -BeFalse
    }
}

Describe 'Windows SDK tools' {
    It 'picks the newest SDK that has the tool' {
        $bin = Join-Path $TestDrive 'bin'
        foreach ($v in '10.0.22621.0', '10.0.26100.0', '10.0.99999.0') { $null = New-Item -ItemType Directory -Path (Join-Path $bin $v 'x64') -Force }
        $null = New-Item -ItemType Directory -Path (Join-Path $bin 'x64') -Force
        foreach ($v in '10.0.22621.0', '10.0.26100.0') { Set-Content -LiteralPath (Join-Path $bin $v 'x64' 'makeappx.exe') -Value '' }
        Find-GuildaWindowsSdkTool -Name 'makeappx.exe' -KitsBin $bin | Should -Be (Join-Path $bin '10.0.26100.0' 'x64' 'makeappx.exe')
        Find-GuildaWindowsSdkTool -Name 'signtool.exe' -KitsBin $bin | Should -BeNullOrEmpty
        Find-GuildaWindowsSdkTool -Name 'makeappx.exe' -KitsBin (Join-Path $TestDrive 'none') | Should -BeNullOrEmpty
    }
}

Describe 'Install script' {
    It 'supports -WhatIf and refuses to run off Windows' {
        $script = Join-Path $RepoRoot 'provisioning/explorer/Install-GuildaExplorerMenu.ps1'
        (Get-Command $script).Parameters.Keys | Should -Contain 'WhatIf'
        if (-not $IsWindows) {
            { & $script -Uninstall } | Should -Throw '*Windows*'
        }
    }
}
