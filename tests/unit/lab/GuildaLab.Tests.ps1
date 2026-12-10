# SPDX-License-Identifier: GPL-3.0-or-later
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.6.0' }

# Pure parts (seed, compose file, gate script, SHA256SUMS) run as they are; the Hyper-V side runs against
# global stubs mocked inside the module, as in tests/unit/vm.

BeforeDiscovery {
    $py = Get-Command python3, python -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    $script:HasYaml = $false
    if ($py) { & $py.Source -I -c 'import yaml' 2>$null; $script:HasYaml = ($LASTEXITCODE -eq 0) }
    $script:HasSh = [bool](Get-Command sh -CommandType Application -ErrorAction SilentlyContinue)
}

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
    $env:GUILDA_LOG_DIR = Join-Path ([IO.Path]::GetTempPath()) "guilda-test-logs-$([guid]::NewGuid())"
    $script:Python = Get-Command python3, python -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1

    $script:HyperVStubs = [ordered]@{
        'New-VM'                  = 'Name, Generation, Path, MemoryStartupBytes, VHDPath, SwitchName'
        'Get-VM'                  = 'Name'
        'Set-VM'                  = 'VM, AutomaticCheckpointsEnabled, CheckpointType, AutomaticStopAction, Notes'
        'Start-VM'                = 'VM'
        'Stop-VM'                 = 'Name, [switch]$TurnOff, [switch]$Force'
        'Remove-VM'               = 'Name, [switch]$Force'
        'Set-VMProcessor'         = 'VM, Count'
        'Set-VMFirmware'          = 'VM, EnableSecureBoot, SecureBootTemplate'
        'Add-VMDvdDrive'          = 'VM, Path'
        'Get-VMDvdDrive'          = 'VMName'
        'Remove-VMDvdDrive'       = 'VMName, ControllerNumber, ControllerLocation'
        'Get-VMSwitch'            = 'Name'
        'New-VMSwitch'            = 'Name, SwitchType, Notes'
        'Remove-VMSwitch'         = 'Name, [switch]$Force'
        'Get-VMNetworkAdapter'    = 'VMName, [switch]$All'
        'Connect-VMNetworkAdapter' = 'VMName, SwitchName'
        'Get-VMCheckpoint'        = 'VMName, Name'
        'Checkpoint-VM'           = 'Name, SnapshotName'
        'Restore-VMCheckpoint'    = 'VMName, Name'
        'Remove-VMCheckpoint'     = 'VMName, Name'
        'Resize-VHD'              = 'Path, SizeBytes'
    }
    foreach ($c in $HyperVStubs.Keys) {
        $params = ($HyperVStubs[$c] -split ',\s*' | ForEach-Object { if ($_ -like '`[*') { $_ } else { "`$$_" } }) -join ', '
        Set-Item -Path "function:global:$c" -Value ([scriptblock]::Create("[CmdletBinding(SupportsShouldProcess)] param($params) "))
    }
    Import-Module (Join-Path $RepoRoot 'tools/lab/GuildaLab.psm1') -Force
    $script:Marker = 'GuildaOS lab VM (managed by tools/lab/GuildaLab.psm1)'
    $script:S = Get-GuildaLabSetting

    function ConvertFrom-YamlWithPython([string]$Text) {
        $Text | & $script:Python.Source -I -c 'import json, sys, yaml; print(json.dumps(yaml.safe_load(sys.stdin.read())))' | ConvertFrom-Json -AsHashtable
    }
    function Get-TestSeed { Get-GuildaLabSeed -LoginSecret 'Abcdefgh2345' -DatabaseSecret 'Zyxwvuts9876' -InstanceId 'guilda-lab-target-test' }
}

AfterAll {
    foreach ($c in $HyperVStubs.Keys) { Remove-Item -Path "function:global:$c" -ErrorAction SilentlyContinue }
    if (Test-Path $env:GUILDA_LOG_DIR) { Remove-Item $env:GUILDA_LOG_DIR -Recurse -Force }
    Remove-Item Env:GUILDA_LOG_DIR -ErrorAction SilentlyContinue
}

Describe 'Lab settings' {
    It 'puts both VMs on one private /24 with fixed addresses' {
        $S.Network | Should -Be '10.66.66.0/24'
        $S.AttackerIp | Should -BeLike '10.66.66.*'
        $S.TargetIp | Should -BeLike '10.66.66.*'
        $S.AttackerIp | Should -Not -Be $S.TargetIp
    }
}

Describe 'Get-GuildaSha256FromSumFile' {
    BeforeAll {
        $script:Sums = @"
04e8f2461a16a44e78a370284471f29616cdd9baf1893df25807b71f985b6c94 *noble-server-cloudimg-amd64.img
9a1e3959c9f4ad9d4752101fd4ff9a43191fb7d72e61fa20e033f9fd235ce794  noble-server-cloudimg-amd64.vmdk
"@
    }
    It 'finds the hash of a file in binary or text mode' {
        Get-GuildaSha256FromSumFile -Text $Sums -FileName 'noble-server-cloudimg-amd64.img' | Should -Be '04E8F2461A16A44E78A370284471F29616CDD9BAF1893DF25807B71F985B6C94'
        Get-GuildaSha256FromSumFile -Text $Sums -FileName 'noble-server-cloudimg-amd64.vmdk' | Should -BeLike '9A1E3959*'
    }
    It 'refuses a file that is not listed, even as a prefix' {
        { Get-GuildaSha256FromSumFile -Text $Sums -FileName 'noble-server-cloudimg-amd64' } | Should -Throw '*not listed*'
    }
}

Describe 'Target seed' {
    It 'publishes the apps on the lab address only, with no restart policy of their own' {
        $compose = Get-GuildaLabComposeFile -TargetIp $S.TargetIp
        $compose | Should -Match ([regex]::Escape("`"$($S.TargetIp):80:80`""))
        $compose | Should -Match ([regex]::Escape("`"$($S.TargetIp):3000:3000`""))
        $compose | Should -Not -Match '0\.0\.0\.0|unless-stopped|always'
        $compose | Should -Not -Match 'p@ssw0rd'
    }

    It 'gates the apps on the absence of a default route' {
        $gate = Get-GuildaLabStartScript
        $gate | Should -Match 'ip route show default'
        $gate.IndexOf('exit 1') | Should -BeLessThan $gate.IndexOf('docker compose')
    }

    It 'gate script is valid sh' -Skip:(-not $HasSh) {
        $file = Join-Path $TestDrive 'gate.sh'
        [IO.File]::WriteAllText($file, (Get-GuildaLabStartScript).Replace("`r`n", "`n"))
        & sh -n $file
        $LASTEXITCODE | Should -Be 0
    }

    It 'writes the three NoCloud files' {
        $seed = Get-TestSeed
        @($seed.Keys) | Should -Be @('user-data', 'meta-data', 'network-config')
        $seed['user-data'] | Should -Match '^#cloud-config'
        $seed['meta-data'] | Should -Match 'instance-id: guilda-lab-target-test'
    }

    It 'parses as YAML with the expected cloud-config' -Skip:(-not $HasYaml) {
        $seed = Get-TestSeed
        $ud = ConvertFrom-YamlWithPython $seed['user-data']
        $ud.users[0].name | Should -Be 'lab'
        $ud.users[0].plain_text_passwd | Should -Be 'Abcdefgh2345'
        $ud.ssh_pwauth | Should -BeFalse
        $ud.packages | Should -Be @('docker.io', 'docker-compose-v2')
        $ud.power_state.mode | Should -Be 'poweroff'
        @($ud.write_files.path) | Should -Contain '/usr/local/sbin/guilda-lab-start'
        ($ud.write_files | Where-Object path -EQ '/opt/guilda-lab/.env').content | Should -Be "DVWA_DB_PASSWORD=Zyxwvuts9876`n"
        ($ud.write_files | Where-Object path -EQ '/usr/local/sbin/guilda-lab-start').content | Should -Be ((Get-GuildaLabStartScript).Replace("`r`n", "`n") + "`n")
        $compose = ConvertFrom-YamlWithPython ($ud.write_files | Where-Object path -EQ '/opt/guilda-lab/compose.yaml').content
        @($compose.services.Keys | Sort-Object) | Should -Be @('db', 'dvwa', 'juice-shop')
        $compose.services.dvwa.environment.DB_PASSWORD | Should -Be '${DVWA_DB_PASSWORD}'
        $net = ConvertFrom-YamlWithPython $seed['network-config']
        $net.ethernets.lab0.addresses | Should -Be @("$($S.TargetIp)/24")
    }

    It 'adds an SSH key when given one' {
        $key = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHZ0ZXN0a2V5 me@pc'
        (Get-GuildaLabSeed -LoginSecret 'Abcdefgh2345' -DatabaseSecret 'Zyxwvuts9876' -SshPublicKey $key)['user-data'] | Should -Match ([regex]::Escape("- $key"))
    }

    It 'refuses <Case>' -ForEach @(
        @{ Case = 'a short login secret'; Login = 'short'; Key = '' }
        @{ Case = 'a secret with YAML characters'; Login = 'abc: def #ghijk'; Key = '' }
        @{ Case = 'a key with a new line'; Login = 'Abcdefgh2345'; Key = "ssh-ed25519 AAAA`nruncmd: [reboot]" }
        @{ Case = 'a private key'; Login = 'Abcdefgh2345'; Key = '-----BEGIN OPENSSH PRIVATE KEY-----' }
    ) {
        { Get-GuildaLabSeed -LoginSecret $Login -DatabaseSecret 'Zyxwvuts9876' -SshPublicKey $Key } | Should -Throw
    }
}

Describe 'New-GuildaLab' {
    BeforeEach {
        Mock -ModuleName GuildaLab Test-GuildaIsAdministrator { $true }
        Mock -ModuleName GuildaLab Get-VM { $null }
        Mock -ModuleName GuildaLab Get-VMSwitch { [pscustomobject]@{ Name = $Name; SwitchType = 'Internal' } }
        Mock -ModuleName GuildaLab New-VM { }
        Mock -ModuleName GuildaLab New-VMSwitch { }
        $script:Img = Join-Path $TestDrive 'noble-server-cloudimg-amd64.img'
        [IO.File]::WriteAllText($Img, 'fake image')
        $script:ImgHash = (Get-FileHash $Img -Algorithm SHA256).Hash
        $script:Kali = Join-Path $TestDrive 'kali.vhdx'
        [IO.File]::WriteAllText($Kali, 'fake vhdx')
    }

    It 'refuses an image whose hash does not match SHA256SUMS' {
        $sums = Join-Path $TestDrive 'SHA256SUMS'
        Set-Content $sums ("{0} *noble-server-cloudimg-amd64.img" -f ('0' * 64))
        { New-GuildaLab -UbuntuImage $Img -UbuntuSha256Sums $sums -KaliVhdx $Kali } | Should -Throw '*hash mismatch*'
        Should -Invoke -ModuleName GuildaLab New-VM -Times 0
    }

    It 'refuses to run without a hash to check' {
        { New-GuildaLab -UbuntuImage $Img -KaliVhdx $Kali } | Should -Throw '*SHA256SUMS*'
    }

    It 'refuses a Kali disk that is not a VHDX' {
        { New-GuildaLab -UbuntuImage $Img -UbuntuSha256 $ImgHash -KaliVhdx $Img } | Should -Throw '*vhdx*'
    }

    It 'refuses to reuse a GuildaLab switch that is not Private' {
        Mock -ModuleName GuildaLab Resolve-GuildaQemuImg { 'qemu-img' }
        { New-GuildaLab -UbuntuImage $Img -UbuntuSha256 $ImgHash -KaliVhdx $Kali -Confirm:$false } | Should -Throw '*not Private*'
        Should -Invoke -ModuleName GuildaLab New-VM -Times 0
    }

    It 'refuses when a lab VM already exists' {
        Mock -ModuleName GuildaLab Get-VM { [pscustomobject]@{ Name = $Name; Notes = $Marker } }
        { New-GuildaLab -UbuntuImage $Img -UbuntuSha256 $ImgHash -KaliVhdx $Kali } | Should -Throw '*already exists*'
    }
}

Describe 'Complete-GuildaLab' {
    BeforeEach {
        Mock -ModuleName GuildaLab Test-GuildaIsAdministrator { $true }
        Mock -ModuleName GuildaLab Get-VM { [pscustomobject]@{ Name = $Name; State = 'Off'; Notes = $Marker } }
        Mock -ModuleName GuildaLab Get-VMDvdDrive { [pscustomobject]@{ Path = 'C:\GuildaLab\vms\guilda-lab-target-seed.iso'; ControllerNumber = 0; ControllerLocation = 1 } }
        Mock -ModuleName GuildaLab Get-VMCheckpoint { $null }
        foreach ($c in 'Connect-VMNetworkAdapter', 'Remove-VMDvdDrive', 'Checkpoint-VM', 'Remove-VMCheckpoint') { Mock -ModuleName GuildaLab $c { } }
        Mock -ModuleName GuildaLab Remove-Item { }
    }

    It 'moves the target to the Private switch, removes the seed and checkpoints both VMs' {
        Complete-GuildaLab
        Should -Invoke -ModuleName GuildaLab Connect-VMNetworkAdapter -Times 1 -ParameterFilter { $VMName -eq 'guilda-lab-target' -and $SwitchName -eq 'GuildaLab' }
        Should -Invoke -ModuleName GuildaLab Remove-VMDvdDrive -Times 1
        Should -Invoke -ModuleName GuildaLab Checkpoint-VM -Times 2 -ParameterFilter { $SnapshotName -eq 'clean' }
    }

    It 'waits for the target to power off and gives up after the timeout' {
        Mock -ModuleName GuildaLab Get-VM { [pscustomobject]@{ Name = $Name; State = 'Running'; Notes = $Marker } }
        $script:Clock = [datetime]'2030-01-01'
        Mock -ModuleName GuildaLab Get-Date { $script:Clock = $script:Clock.AddMinutes(1); $script:Clock }
        Mock -ModuleName GuildaLab Start-Sleep { }
        { Complete-GuildaLab -TimeoutMinutes 1 } | Should -Throw '*still running*'
        Should -Invoke -ModuleName GuildaLab Connect-VMNetworkAdapter -Times 0
    }

    It 'changes nothing with -WhatIf' {
        Complete-GuildaLab -WhatIf
        Should -Invoke -ModuleName GuildaLab Connect-VMNetworkAdapter -Times 0
        Should -Invoke -ModuleName GuildaLab Checkpoint-VM -Times 0
    }

    It 'refuses VMs it did not create' {
        Mock -ModuleName GuildaLab Get-VM { [pscustomobject]@{ Name = $Name; State = 'Off'; Notes = 'someone else' } }
        { Complete-GuildaLab } | Should -Throw '*Refusing*'
    }
}

Describe 'Restore-GuildaLab and Remove-GuildaLab' {
    BeforeEach {
        Mock -ModuleName GuildaLab Test-GuildaIsAdministrator { $true }
        Mock -ModuleName GuildaLab Get-VM { [pscustomobject]@{ Name = $Name; State = 'Running'; Notes = $Marker } }
        Mock -ModuleName GuildaLab Get-VMCheckpoint { [pscustomobject]@{ Name = 'clean' } }
        foreach ($c in 'Stop-VM', 'Restore-VMCheckpoint', 'Remove-VM', 'Remove-VMSwitch') { Mock -ModuleName GuildaLab $c { } }
    }

    It 'restores both VMs to clean, turning them off first' {
        Restore-GuildaLab -Confirm:$false
        Should -Invoke -ModuleName GuildaLab Stop-VM -Times 2
        Should -Invoke -ModuleName GuildaLab Restore-VMCheckpoint -Times 2 -ParameterFilter { $Name -eq 'clean' }
    }

    It 'removes the VMs and the switch it created when nothing else uses it' {
        Mock -ModuleName GuildaLab Get-VMSwitch { [pscustomobject]@{ Name = 'GuildaLab'; Notes = 'GuildaOS lab switch (managed by tools/lab/GuildaLab.psm1)' } }
        Mock -ModuleName GuildaLab Get-VMNetworkAdapter { @() }
        Remove-GuildaLab -VmRoot (Join-Path $TestDrive 'none') -Confirm:$false
        Should -Invoke -ModuleName GuildaLab Remove-VM -Times 2
        Should -Invoke -ModuleName GuildaLab Remove-VMSwitch -Times 1
    }

    It 'keeps a switch it did not create, or one still in use' {
        Mock -ModuleName GuildaLab Get-VMSwitch { [pscustomobject]@{ Name = 'GuildaLab'; Notes = '' } }
        Remove-GuildaLab -VmRoot (Join-Path $TestDrive 'none') -Confirm:$false
        Mock -ModuleName GuildaLab Get-VMSwitch { [pscustomobject]@{ Name = 'GuildaLab'; Notes = 'GuildaOS lab switch (managed by tools/lab/GuildaLab.psm1)' } }
        Mock -ModuleName GuildaLab Get-VMNetworkAdapter { [pscustomobject]@{ SwitchName = 'GuildaLab' } }
        Remove-GuildaLab -VmRoot (Join-Path $TestDrive 'none') -Confirm:$false
        Should -Invoke -ModuleName GuildaLab Remove-VMSwitch -Times 0
    }
}
