# SPDX-License-Identifier: GPL-3.0-or-later
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.6.0' }
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '', Justification = 'Test fixtures with dummy passwords.')]
param()

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
    Import-Module (Join-Path $RepoRoot 'provisioning/unattend/Guilda.Unattend.psm1') -Force
    $script:Pw = ConvertTo-SecureString 'Corr3ct-Horse' -AsPlainText -Force

    function script:Get-Doc {
        param([hashtable]$Extra = @{})
        $xml = New-GuildaUnattendXml -UserName 'guilda' -Password $Pw @Extra
        $doc = [xml]$xml
        $ns = [Xml.XmlNamespaceManager]::new($doc.NameTable)
        $ns.AddNamespace('u', 'urn:schemas-microsoft-com:unattend')
        [pscustomobject]@{ Xml = $xml; Doc = $doc; Ns = $ns }
    }
    function script:Select-Text {
        param($D, [string]$XPath)
        @($D.Doc.SelectNodes($XPath, $D.Ns) | ForEach-Object { if ($_ -is [Xml.XmlAttribute]) { $_.Value } else { $_.InnerText } })
    }
}

Describe 'New-GuildaUnattendXml' {
    It 'produces well-formed XML with the three passes' {
        $d = Get-Doc
        (Select-Text $d '//u:settings/@pass') | Should -Be @('windowsPE', 'specialize', 'oobeSystem')
    }

    It 'defaults to es-ES with the Spanish keyboard and the Madrid time zone' {
        $d = Get-Doc
        Select-Text $d '//u:settings[@pass="windowsPE"]//u:SetupUILanguage/u:UILanguage' | Should -Be 'es-ES'
        Select-Text $d '//u:settings[@pass="oobeSystem"]//u:InputLocale' | Should -Be '0c0a:0000040a'
        Select-Text $d '//u:settings[@pass="oobeSystem"]//u:TimeZone' | Should -Be 'Romance Standard Time'
    }

    It 'creates a local administrator with the documented LocalAccounts element' {
        $d = Get-Doc
        Select-Text $d '//u:LocalAccount/u:Name' | Should -Be 'guilda'
        Select-Text $d '//u:LocalAccount/u:Group' | Should -Be 'Administrators'
        Select-Text $d '//u:OOBE/u:HideOnlineAccountScreens' | Should -Be 'true'
        $d.Xml | Should -Not -Match 'bypassnro|localonly'
    }

    It 'never writes the password in clear text' {
        $d = Get-Doc
        $d.Xml | Should -Not -Match 'Corr3ct-Horse'
        $encoded = Select-Text $d '//u:LocalAccount/u:Password/u:Value'
        [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($encoded)) | Should -Be 'Corr3ct-HorsePassword'
        Select-Text $d '//u:LocalAccount/u:Password/u:PlainText' | Should -Be 'false'
    }

    It 'does not touch disks by default (Setup asks)' {
        $d = Get-Doc
        $d.Doc.SelectNodes('//u:DiskConfiguration', $d.Ns).Count | Should -Be 0
        $d.Doc.SelectNodes('//u:InstallTo', $d.Ns).Count | Should -Be 0
    }

    It 'refuses to wipe disk 0 without explicit confirmation' {
        { Get-Doc -Extra @{ DiskMode = 'WipeDisk0' } } | Should -Throw '*ConfirmWipeDisk0*'
    }

    It 'creates an EFI/MSR/Windows GPT layout when wiping is confirmed' {
        $d = Get-Doc -Extra @{ DiskMode = 'WipeDisk0'; ConfirmWipeDisk0 = $true }
        Select-Text $d '//u:CreatePartition/u:Type' | Should -Be @('EFI', 'MSR', 'Primary')
        Select-Text $d '//u:InstallTo/u:PartitionID' | Should -Be '3'
    }

    It 'selects the edition by image name' {
        $d = Get-Doc -Extra @{ ImageName = 'Windows 11 Pro' }
        Select-Text $d '//u:InstallFrom/u:MetaData/u:Value' | Should -Be 'Windows 11 Pro'
    }

    It 'optionally requires a new password at the next sign-in' {
        $d = Get-Doc -Extra @{ ForcePasswordChange = $true }
        Select-Text $d '//u:FirstLogonCommands/u:SynchronousCommand/u:CommandLine' | Should -Be 'net user "guilda" /logonpasswordchg:yes'
    }

    It 'rejects <case>' -ForEach @(
        @{ case = 'reserved account names'; extra = @{ UserName = 'Administrator' }; err = '*reserved*' }
        @{ case = 'unsafe user names'; extra = @{ UserName = 'a"b' }; err = '*UserName*' }
        @{ case = 'computer names over 15 characters'; extra = @{ ComputerName = 'A234567890123456' }; err = '*ComputerName*' }
        @{ case = 'short passwords'; extra = @{ Password = (ConvertTo-SecureString 'short' -AsPlainText -Force) }; err = '*8 characters*' }
        @{ case = 'malformed input locales'; extra = @{ InputLocale = 'es-ES' }; err = '*InputLocale*' }
    ) {
        $p = @{ UserName = 'guilda'; Password = $Pw }
        foreach ($k in $extra.Keys) { $p[$k] = $extra[$k] }
        { New-GuildaUnattendXml @p } | Should -Throw $err
    }
}
