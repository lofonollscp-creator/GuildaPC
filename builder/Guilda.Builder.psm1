# SPDX-License-Identifier: GPL-3.0-or-later
# GuildaOS local ISO builder (milestone W3, ADR-0011).
#
# Builds a LOCAL installation ISO from the owner's official Windows 11 ISO: verify, extract,
# mount install.wim, integrate updates, remove Store-reinstallable apps, inject the GuildaOS layer,
# write autounattend.xml, clean up, export and write a hybrid BIOS+UEFI ISO with oscdimg.
#
# Rules (spec section 9, CLAUDE.md hard rules):
# - The boot files of the source media are reused as they are: the signed boot manager is never
#   modified (Secure Boot, 2023 CA transition, ADR-0006).
# - Servicing, Windows Update, Defender, WebView2, the Store and winget are never removed.
# - No activation tricks, no product keys, nothing published: the output stays on this machine.
#
# Layout: the platform backends below are thin wrappers over DISM / Storage / oscdimg and are
# mocked in tests. Stages live in builder/stages/NN-name.ps1 and only call exported functions.

#Requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot '../tools/common/Guilda.Common.psm1') -Force
# Used by stages 05 (profile Appx list) and 07 (autounattend.xml).
Import-Module (Join-Path $PSScriptRoot '../provisioning/modules/Guilda.Provision/Guilda.Provision.psm1')
Import-Module (Join-Path $PSScriptRoot '../provisioning/unattend/Guilda.Unattend.psm1')

$script:Component = 'builder'
$script:MinFreeGB = 40
$script:UpdateKinds = 'SSU', 'Checkpoint', 'LCU', 'DotNet'
$script:UpdateHostPattern = '^(([a-z0-9-]+\.)*windowsupdate\.com|([a-z0-9-]+\.)*delivery\.mp\.microsoft\.com|download\.microsoft\.com)$'
# Packages that must never be removed from an image, whatever a profile says.
$script:ProtectedAppx = @(
    'Microsoft.WindowsStore', 'Microsoft.DesktopAppInstaller', 'Microsoft.SecHealthUI', 'Microsoft.StorePurchaseApp',
    'Microsoft.WindowsAppRuntime*', 'Microsoft.VCLibs*', 'Microsoft.UI.Xaml*', 'Microsoft.NET.Native*',
    'Microsoft.WebView2*', 'Microsoft.Win32WebViewHost', 'Microsoft.AAD.BrokerPlugin', 'MicrosoftWindows.Client.*',
    'Microsoft.Windows.*', 'windows.*'
)
$script:ProtectedFeatures = @('Windows-Defender*', 'Microsoft-Windows-Subsystem-Defender*', 'WindowsUpdate*', 'Printing-*')
# Microsoft code-signing roots that update and installer signatures must chain to (SHA-1 thumbprints,
# taken from the certificates published at www.microsoft.com/pki/certs on 2026-12-10).
$script:MicrosoftRootThumbprints = @(
    '8F43288AD272F3103B6FB1428485EA3014C0BCFE'   # Microsoft Root Certificate Authority 2011
    '3B1EFD3A66EA28B16697394703A72CA340A05BD5'   # Microsoft Root Certificate Authority 2010
)
$script:AdkOscdimgRelative = 'Windows Kits\10\Assessment and Deployment Kit\Deployment Tools\amd64\Oscdimg\oscdimg.exe'

# =================================================================================================
# Platform backends (Windows only; mocked in tests)
# =================================================================================================

function Get-GuildaFreeSpaceGB {
    <# Free space, in GB, of the drive that holds Path. #>
    [CmdletBinding()]
    [OutputType([double])]
    param([Parameter(Mandatory)][string]$Path)
    $full = [IO.Path]::GetFullPath($Path)
    $drive = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($full))
    [math]::Round($drive.AvailableFreeSpace / 1GB, 1)
}

function Find-GuildaOscdimg {
    <# Returns the path of oscdimg.exe from the Windows ADK Deployment Tools, or $null. #>
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$AdkRoot)
    $candidates = @()
    if ($AdkRoot) { $candidates += Join-Path $AdkRoot 'Deployment Tools\amd64\Oscdimg\oscdimg.exe' }
    foreach ($pf in ${env:ProgramFiles(x86)}, $env:ProgramFiles) { if ($pf) { $candidates += Join-Path $pf $script:AdkOscdimgRelative } }
    $candidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
}

function Mount-GuildaIso {
    <# Mounts an ISO read-only and returns its root (e.g. E:\). #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Path)
    if (-not $PSCmdlet.ShouldProcess($Path, 'Mount ISO read-only')) { return $null }
    $img = Mount-DiskImage -ImagePath $Path -Access ReadOnly -StorageType ISO -PassThru
    $letter = ($img | Get-Volume).DriveLetter
    if (-not $letter) { throw "The ISO was mounted but got no drive letter: $Path" }
    "${letter}:\"
}

function Dismount-GuildaIso {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$Path)
    if (-not $PSCmdlet.ShouldProcess($Path, 'Dismount ISO')) { return }
    $null = Dismount-DiskImage -ImagePath $Path
}

function Copy-GuildaDirectory {
    <# Mirrors a directory tree with robocopy (exit codes 0-7 mean success). #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$Source, [Parameter(Mandatory)][string]$Destination, [string[]]$ExcludeDirectory = @())
    if (-not $PSCmdlet.ShouldProcess("$Source -> $Destination", 'robocopy /E')) { return }
    $robocopyArgs = @($Source, $Destination, '/E', '/R:2', '/W:2', '/NFL', '/NDL', '/NP', '/NJH')
    if ($ExcludeDirectory) { $robocopyArgs += '/XD'; $robocopyArgs += $ExcludeDirectory }
    $null = & robocopy.exe @robocopyArgs
    if ($LASTEXITCODE -ge 8) { throw "robocopy failed with exit code $LASTEXITCODE ($Source -> $Destination)." }
}

function Get-GuildaWimImage {
    <# Lists the images (Index, Name, Edition) of a WIM or ESD. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ImagePath)
    Get-WindowsImage -ImagePath $ImagePath | ForEach-Object {
        [pscustomobject]@{ Index = [int]$_.ImageIndex; Name = [string]$_.ImageName }
    }
}

function Export-GuildaWimImage {
    <# Exports one index of a WIM/ESD into a new WIM (maximum compression). #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$SourceImagePath, [Parameter(Mandatory)][int]$SourceIndex, [Parameter(Mandatory)][string]$DestinationImagePath)
    if (-not $PSCmdlet.ShouldProcess("$SourceImagePath #$SourceIndex -> $DestinationImagePath", 'Export-WindowsImage')) { return }
    $null = Export-WindowsImage -SourceImagePath $SourceImagePath -SourceIndex $SourceIndex -DestinationImagePath $DestinationImagePath -CompressionType Max -CheckIntegrity
}

function Mount-GuildaWim {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$ImagePath, [Parameter(Mandatory)][int]$Index, [Parameter(Mandatory)][string]$MountDir)
    if (-not $PSCmdlet.ShouldProcess("$ImagePath #$Index -> $MountDir", 'Mount-WindowsImage')) { return }
    if (-not (Test-Path -LiteralPath $MountDir)) { $null = New-Item -ItemType Directory -Path $MountDir -Force }
    $null = Mount-WindowsImage -ImagePath $ImagePath -Index $Index -Path $MountDir
}

function Dismount-GuildaWim {
    <# Unmounts the image, saving (-Save) or discarding the changes. #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$MountDir, [switch]$Save)
    $what = if ($Save) { 'Dismount-WindowsImage -Save' } else { 'Dismount-WindowsImage -Discard' }
    if (-not $PSCmdlet.ShouldProcess($MountDir, $what)) { return }
    if ($Save) { $null = Dismount-WindowsImage -Path $MountDir -Save -CheckIntegrity }
    else { $null = Dismount-WindowsImage -Path $MountDir -Discard }
}

function Add-GuildaImagePackage {
    <# Adds an update package (.msu/.cab) to the mounted image. Checkpoints are found in its folder. #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$MountDir, [Parameter(Mandatory)][string]$PackagePath)
    if (-not $PSCmdlet.ShouldProcess("$PackagePath -> $MountDir", 'Add-WindowsPackage')) { return }
    $null = Add-WindowsPackage -Path $MountDir -PackagePath $PackagePath
}

function Get-GuildaImageAppx {
    <# Provisioned Appx packages of the mounted image: DisplayName, PackageName. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$MountDir)
    Get-AppxProvisionedPackage -Path $MountDir | ForEach-Object { [pscustomobject]@{ DisplayName = $_.DisplayName; PackageName = $_.PackageName } }
}

function Remove-GuildaImageAppx {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$MountDir, [Parameter(Mandatory)][string]$PackageName)
    if (-not $PSCmdlet.ShouldProcess($PackageName, 'Remove-AppxProvisionedPackage (offline image)')) { return }
    $null = Remove-AppxProvisionedPackage -Path $MountDir -PackageName $PackageName
}

function Get-GuildaImageFeatureState {
    <# 'Enabled', 'Disabled' or 'Absent' for an optional feature of the mounted image. #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$MountDir, [Parameter(Mandatory)][string]$FeatureName)
    $f = Get-WindowsOptionalFeature -Path $MountDir -FeatureName $FeatureName -ErrorAction SilentlyContinue
    if (-not $f) { return 'Absent' }
    if ($f.State.ToString() -like 'Enabled*') { 'Enabled' } else { 'Disabled' }
}

function Disable-GuildaImageFeature {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$MountDir, [Parameter(Mandatory)][string]$FeatureName)
    if (-not $PSCmdlet.ShouldProcess($FeatureName, 'Disable-WindowsOptionalFeature (offline image)')) { return }
    $null = Disable-WindowsOptionalFeature -Path $MountDir -FeatureName $FeatureName
}

function Add-GuildaImageDriver {
    <# Injects every .inf under DriverPath into the mounted image. #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$MountDir, [Parameter(Mandatory)][string]$DriverPath)
    if (-not $PSCmdlet.ShouldProcess("$DriverPath -> $MountDir", 'Add-WindowsDriver -Recurse')) { return }
    $null = Add-WindowsDriver -Path $MountDir -Driver $DriverPath -Recurse
}

function Invoke-GuildaComponentCleanup {
    <# DISM /Cleanup-Image /StartComponentCleanup on the mounted image. Never /ResetBase (ADR-0011). #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$MountDir)
    if (-not $PSCmdlet.ShouldProcess($MountDir, 'Repair-WindowsImage -StartComponentCleanup')) { return }
    $null = Repair-WindowsImage -Path $MountDir -StartComponentCleanup
}

function Save-GuildaDownload {
    <# Downloads a file over HTTPS. #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$Url, [Parameter(Mandatory)][string]$Destination)
    if (-not $PSCmdlet.ShouldProcess($Url, "Download to $Destination")) { return }
    $dir = Split-Path -Parent $Destination
    if (-not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Path $dir -Force }
    Invoke-WebRequest -Uri $Url -OutFile $Destination -UseBasicParsing
}

function Get-GuildaCertificateChain {
    <# Thumbprints of the certificate chain of a signer, leaf first and root last (uppercase hex). #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory)][Security.Cryptography.X509Certificates.X509Certificate2]$Certificate)
    $chain = [Security.Cryptography.X509Certificates.X509Chain]::new()
    try {
        # Only the shape of the chain is read here: trust (expiry against the timestamp, revocation) was
        # already decided by Get-AuthenticodeSignature, so this build must not reach the network.
        $chain.ChainPolicy.RevocationMode = [Security.Cryptography.X509Certificates.X509RevocationMode]::NoCheck
        $null = $chain.Build($Certificate)
        , @($chain.ChainElements | ForEach-Object { $_.Certificate.Thumbprint.ToUpperInvariant() })
    } finally { $chain.Dispose() }
}

function Test-GuildaMicrosoftSignature {
    <#
    True when the file has a valid Authenticode signature whose signer is Microsoft Corporation and whose
    chain ends in a pinned Microsoft root (see Test-GuildaMicrosoftSigner). Works for .msu, .msi and .exe.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Path)
    $sig = Get-AuthenticodeSignature -LiteralPath $Path
    if ($sig.Status -ne 'Valid' -or -not $sig.SignerCertificate) {
        Write-GuildaLog -Component $script:Component -Level Warning -Message "${Path}: Authenticode status $($sig.Status). $($sig.StatusMessage)"
        return $false
    }
    $chain = Get-GuildaCertificateChain -Certificate $sig.SignerCertificate
    $ok = Test-GuildaMicrosoftSigner -Certificate $sig.SignerCertificate -ChainThumbprint $chain
    if (-not $ok) {
        Write-GuildaLog -Component $script:Component -Level Warning -Message ("${Path}: signed by '$($sig.SignerCertificate.Subject)', chain " +
            "$($chain -join ' > '); expected O=Microsoft Corporation and a Microsoft root. An incomplete chain usually means the " +
            'intermediate certificate could not be downloaded (no network).')
    }
    $ok
}

function Test-GuildaPublisherSignature {
    <#
    True when the file has a valid Authenticode signature (Windows decides trust, expiry and revocation)
    and its signer's organisation (O=) is exactly -Organization. Used for the Python installer, signed by
    the Python Software Foundation.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Organization)
    $sig = Get-AuthenticodeSignature -LiteralPath $Path
    if ($sig.Status -ne 'Valid' -or -not $sig.SignerCertificate) {
        Write-GuildaLog -Component $script:Component -Level Warning -Message "${Path}: Authenticode status $($sig.Status). $($sig.StatusMessage)"
        return $false
    }
    $org = Get-GuildaCertificateOrganization -Certificate $sig.SignerCertificate
    if ($org -cne $Organization) {
        Write-GuildaLog -Component $script:Component -Level Warning -Message "${Path}: signed by '$($sig.SignerCertificate.Subject)'; expected O=$Organization."
        return $false
    }
    $true
}

function Expand-GuildaReleaseBundle {
    <#
    Unpacks a release zip into -Destination (emptied first) and returns the bundle folder: the single
    top-level folder of the zip, which holds manifest.json (Complete-GuildaReleaseBundle zips the folder
    itself). Entries that would land outside -Destination are refused.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$ZipPath, [Parameter(Mandatory)][string]$Destination)
    if (-not $PSCmdlet.ShouldProcess($Destination, "Unpack $ZipPath")) { return }
    if (Test-Path -LiteralPath $Destination) { Remove-Item -LiteralPath $Destination -Recurse -Force }
    $null = New-Item -ItemType Directory -Path $Destination -Force
    $root = [IO.Path]::GetFullPath($Destination).TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead($ZipPath)
    try {
        foreach ($entry in $zip.Entries) {
            $target = [IO.Path]::GetFullPath((Join-Path $root $entry.FullName))
            if (-not $target.StartsWith($root, [StringComparison]::Ordinal)) { throw "Zip entry outside the destination: $($entry.FullName)" }
            if ($entry.FullName.EndsWith('/') -or $entry.FullName.EndsWith('\')) { $null = New-Item -ItemType Directory -Path $target -Force; continue }
            $null = New-Item -ItemType Directory -Path (Split-Path -Parent $target) -Force
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $target, $false)
        }
    } finally { $zip.Dispose() }
    $top = @(Get-ChildItem -LiteralPath $Destination -Force)
    if ($top.Count -ne 1 -or -not $top[0].PSIsContainer -or -not (Test-Path -LiteralPath (Join-Path $top[0].FullName 'manifest.json'))) {
        throw "$ZipPath is not a GuildaOS release zip: expected one folder with manifest.json at the top."
    }
    $top[0].FullName
}

function Invoke-GuildaOscdimg {
    <# Runs oscdimg.exe with the given arguments and throws on a non-zero exit code. #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$OscdimgPath, [Parameter(Mandatory)][string[]]$ArgumentList)
    if (-not $PSCmdlet.ShouldProcess($ArgumentList[-1], 'oscdimg')) { return }
    $out = & $OscdimgPath @ArgumentList 2>&1
    if ($LASTEXITCODE -ne 0) { throw "oscdimg failed ($LASTEXITCODE): $($out | Select-Object -Last 5)" }
}

# =================================================================================================
# Pure helpers (tested directly)
# =================================================================================================

function Get-GuildaCertificateOrganization {
    <# The O= value of a certificate subject, read from the parsed name (never by matching the subject string). #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][Security.Cryptography.X509Certificates.X509Certificate2]$Certificate)
    foreach ($rdn in $Certificate.SubjectName.EnumerateRelativeDistinguishedNames()) {
        if ($rdn.HasMultipleElements) { continue }
        if ($rdn.GetSingleElementType().Value -eq '2.5.4.10') { return $rdn.GetSingleElementValue() }
    }
    $null
}

function Test-GuildaMicrosoftSigner {
    <#
    The trust decision for update and installer signatures: the signer organisation is exactly
    "Microsoft Corporation" and the chain ends in one of the pinned Microsoft code-signing roots. A valid
    signature from any other public CA (or from a certificate that merely contains "Microsoft" in its
    name) is refused. Verified on a real 2026-12 .msu: docs/verification/2026-12-w3.md.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][Security.Cryptography.X509Certificates.X509Certificate2]$Certificate,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$ChainThumbprint
    )
    if ((Get-GuildaCertificateOrganization -Certificate $Certificate) -cne 'Microsoft Corporation') { return $false }
    if ($ChainThumbprint.Count -lt 2) { return $false }   # a self-signed leaf is never a Microsoft signer
    $ChainThumbprint[-1].ToUpperInvariant() -in $script:MicrosoftRootThumbprints
}

function Get-GuildaUpdateManifest {
    <#
    .SYNOPSIS
        Loads and validates builder/manifests/updates.json.
    .DESCRIPTION
        Each update: kb (KB1234567), title, kind (SSU | Checkpoint | LCU | DotNet), order (int),
        windowsVersion (e.g. 26H2), arch (x64), url (HTTPS, Microsoft Update hosts only),
        fileName (.msu/.cab), sha256, source (catalog page), verifiedOn (YYYY-MM-DD).
        A Checkpoint must come before the LCU of the same version; there is at most one LCU per version.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Update manifest not found: $Path" }
    $m = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    if ($m.schemaVersion -ne 1) { throw "Unsupported update manifest schemaVersion '$($m.schemaVersion)' (expected 1)." }
    $updates = @($m.updates | Where-Object { $_ })
    foreach ($u in $updates) {
        foreach ($f in 'kb', 'title', 'kind', 'order', 'windowsVersion', 'arch', 'url', 'fileName', 'sha256', 'source', 'verifiedOn') {
            if (-not ($u.PSObject.Properties.Name -contains $f) -or [string]::IsNullOrWhiteSpace([string]$u.$f)) { throw "Update manifest entry is missing '$f': $($u | ConvertTo-Json -Compress)" }
        }
        if ($u.kb -notmatch '^KB\d{6,8}$') { throw "Invalid kb '$($u.kb)'." }
        if ($u.kind -notin $script:UpdateKinds) { throw "$($u.kb): kind must be one of $($script:UpdateKinds -join ', ')." }
        if ($u.arch -ne 'x64') { throw "$($u.kb): only x64 is supported (ADR-0008)." }
        if ($u.windowsVersion -notmatch '^\d{2}H\d$') { throw "$($u.kb): windowsVersion must look like 26H2." }
        if ($u.fileName -notmatch '^[A-Za-z0-9._-]+\.(msu|cab)$') { throw "$($u.kb): fileName must be a plain .msu/.cab file name." }
        if (-not (Test-GuildaSha256Format -Value $u.sha256)) { throw "$($u.kb): invalid sha256." }
        $uri = $null
        if (-not [Uri]::TryCreate([string]$u.url, 'Absolute', [ref]$uri) -or $uri.Scheme -ne 'https' -or $uri.Host -notmatch $script:UpdateHostPattern) {
            throw "$($u.kb): url must be HTTPS on a Microsoft Update download host."
        }
    }
    foreach ($group in $updates | Group-Object windowsVersion) {
        $lcu = @($group.Group | Where-Object kind -EQ 'LCU')
        if ($lcu.Count -gt 1) { throw "More than one LCU for $($group.Name): keep only the latest." }
        foreach ($cp in $group.Group | Where-Object kind -EQ 'Checkpoint') {
            if ($lcu.Count -eq 0) { throw "$($cp.kb): a Checkpoint needs the LCU it leads to in the same manifest." }
            if ([int]$cp.order -ge [int]$lcu[0].order) { throw "$($cp.kb): a Checkpoint must have a lower order than the LCU." }
        }
    }
    $m
}

function Get-GuildaOscdimgArgument {
    <#
    .SYNOPSIS
        Arguments for a hybrid BIOS + UEFI install ISO, using the boot files of the source media.
    .DESCRIPTION
        oscdimg -m -o -u2 -udfver102 -l<label> -bootdata:2#p0,e,b<etfsboot.com>#pEF,e,b<efisys.bin> <src> <iso>
        The boot files are taken from the extracted media as they are, so the signed boot manager is
        exactly Microsoft's. -NoPrompt uses efisys_noprompt.bin (no "press any key" on UEFI; VMs).
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)][string]$SourceDir, [Parameter(Mandatory)][string]$IsoPath,
        [ValidatePattern('^[A-Z0-9_]{1,32}$')][string]$Label = 'GUILDAOS_W11',
        [switch]$NoPrompt
    )
    $etfs = Join-Path $SourceDir 'boot/etfsboot.com'
    $efiName = if ($NoPrompt) { 'efisys_noprompt.bin' } else { 'efisys.bin' }
    $efi = Join-Path $SourceDir "efi/microsoft/boot/$efiName"
    foreach ($f in $etfs, $efi) { if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { throw "Boot file not found in the extracted media: $f" } }
    @('-m', '-o', '-u2', '-udfver102', "-l$Label", "-bootdata:2#p0,e,b$etfs#pEF,e,b$efi", $SourceDir, $IsoPath)
}

function Get-GuildaSha256SumsEntry {
    <# The lowercase SHA-256 that a SHA256SUMS file ("<hash>  <name>" or "<hash> *<name>" lines) lists for -FileName, or $null. #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$FileName)
    foreach ($line in Get-Content -LiteralPath $Path) {
        if ($line -match '^([0-9A-Fa-f]{64}) [ *](.+)$' -and $Matches[2].Trim() -ceq $FileName) { return $Matches[1].ToLowerInvariant() }
    }
    $null
}

function Get-GuildaPythonInstallerVersion {
    <#
    The MAJOR.MINOR of an official python.org Windows x64 installer, read from its file name
    (python-3.14.2-amd64.exe -> 3.14), or $null when the name is not one. Pre-releases are refused.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$FileName)
    if ($FileName -cmatch '^python-(3\.\d{1,2})\.\d{1,2}-amd64\.exe$') { return $Matches[1] }
    $null
}

function Get-GuildaFirstLogonCommand {
    <#
    .SYNOPSIS
        The first sign-in steps, as lines of %ProgramData%\GuildaOS\setup\firstlogon.cmd: install PowerShell 7
        (MSI injected by stage 06), then, with a release bundle, Python for all users and GuildaOS itself,
        then apply a profile.
    .DESCRIPTION
        One FirstLogonCommand runs that script, elevated, at the first sign-in of an administrator, before
        the desktop. One script, because Microsoft documents that FirstLogonCommands now start together
        and do not wait for each other; inside the script each step waits for the previous one (start /wait
        for the installers, which are GUI programs). FirstLogonCommands are used instead of
        SetupComplete.cmd, which Windows skips when an OEM product key is used (physical PCs with a firmware
        key). Output goes to %ProgramData%\GuildaOS\logs.
        -ProfileName ask does not apply a profile: Select-GuildaProfile.ps1 -Register checks the hardware
        and opens a menu at the desktop, where the person chooses the profile (ADR-0021 amendment).
        GuildaOS is installed before the profile: it needs no network, so a profile that fails for lack of
        network (winget) does not leave the PC without GuildaOS.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [AllowEmptyString()][ValidatePattern('^$|^[a-z0-9][a-z0-9-]{0,31}$')][string]$ProfileName = '',
        # The release bundle's components to install (Install-GuildaOS.ps1 -Component); empty = no bundle.
        [ValidateSet('Layer', 'Runtime', 'PrivSvc', 'Shell', 'Terminal', 'Chat', 'ClaudeCode')][string[]]$BundleComponent = @(),
        # The python.org installer's file name, as injected into %ProgramData%\GuildaOS\setup.
        [AllowEmptyString()][ValidatePattern('^$|^python-3\.\d{1,2}\.\d{1,2}-amd64\.exe$')][string]$PythonInstaller = '',
        # Who may use GuildaPrivSvc (the unattended local account).
        [AllowEmptyString()][ValidatePattern('^$|^[A-Za-z0-9][A-Za-z0-9._-]{0,19}$')][string]$Member = ''
    )
    if (-not $ProfileName -and $BundleComponent.Count -eq 0) { throw 'Nothing to run at the first sign-in: give a profile, bundle components, or both.' }
    if ($BundleComponent.Count -and -not $Member) { throw 'Installing the bundle needs -Member (the account that may use GuildaPrivSvc).' }
    $logs = '%ProgramData%\GuildaOS\logs'
    $setup = '%ProgramData%\GuildaOS\setup'
    $pwsh = '"%ProgramFiles%\PowerShell\7\pwsh.exe" -NoProfile'
    $commands = [Collections.Generic.List[string]]::new()
    $commands.Add("start `"`" /wait msiexec.exe /i `"$setup\PowerShell-x64.msi`" /quiet /norestart ADD_PATH=1 USE_MU=1 ENABLE_MU=1 /l*v `"$logs\powershell-msi.log`"")
    if ($PythonInstaller) {
        # The full installer's documented unattended options (docs.python.org, "Installing without UI").
        $commands.Add("start `"`" /wait `"$setup\$PythonInstaller`" /quiet InstallAllUsers=1 PrependPath=1 Include_test=0 Include_launcher=1 InstallLauncherAllUsers=1 /log `"$logs\python-install.log`"")
    }
    if ($BundleComponent.Count) {
        # -Command, not -File: -File would pass "Runtime,PrivSvc" as one string to the string[] parameter.
        $components = ($BundleComponent | Select-Object -Unique) -join ','
        $commands.Add("$pwsh -Command `"& '$setup\bundle\Install-GuildaOS.ps1' -Component $components -Member '$Member'; exit [int](-not `$?)`" >> `"$logs\guildaos-install.log`" 2>&1")
    }
    if ($ProfileName) {
        $commands.Add($(if ($ProfileName -eq 'ask') {
                    "$pwsh -File `"%ProgramData%\GuildaOS\layer\provisioning\Select-GuildaProfile.ps1`" -Register >> `"$logs\firstlogon.log`" 2>&1"
                } else {
                    "$pwsh -File `"%ProgramData%\GuildaOS\layer\provisioning\Invoke-GuildaProvision.ps1`" -Profile $ProfileName -NoRestorePoint >> `"$logs\firstlogon.log`" 2>&1"
                }))
    }
    foreach ($c in $commands) { if ($c.Length -gt 1024) { throw "A first-logon command is longer than 1024 characters: $c" } }
    @($commands)
}

# The one FirstLogonCommand of an ISO with first sign-in steps: it runs setup\firstlogon.cmd (stage 06).
$script:FirstLogonRunner = 'cmd.exe /c ""%ProgramData%\GuildaOS\setup\firstlogon.cmd" >> "%ProgramData%\GuildaOS\logs\firstlogon-steps.log" 2>&1"'

function Get-GuildaFirstLogonScript {
    <#
    .SYNOPSIS
        The text of %ProgramData%\GuildaOS\setup\firstlogon.cmd: the steps of Get-GuildaFirstLogonCommand,
        one after another, and the FirstLogonCommand that runs it (Get-GuildaFirstLogonRunner).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyString()][string]$ProfileName = '',
        [string[]]$BundleComponent = @(),
        [AllowEmptyString()][string]$PythonInstaller = '',
        [AllowEmptyString()][string]$Member = ''
    )
    $steps = @(Get-GuildaFirstLogonCommand @PSBoundParameters)
    $lines = @('@echo off', 'rem GuildaOS first sign-in, written by the ISO builder. Each step waits for the previous one.')
    $i = 0
    foreach ($s in $steps) { $i++; $lines += "echo [%date% %time%] step $i of $($steps.Count)"; $lines += $s }
    $lines += 'echo [%date% %time%] done'
    ($lines -join "`r`n") + "`r`n"
}

function Get-GuildaFirstLogonRunner {
    <# The single FirstLogonCommand that runs %ProgramData%\GuildaOS\setup\firstlogon.cmd. #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    $script:FirstLogonRunner
}

function Get-GuildaGitHubRepository {
    <# The "owner/repo" of a GitHub remote URL (https or ssh), or $null for anything else. #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$RemoteUrl)
    if ($RemoteUrl -match '^(?:https://github\.com/|git@github\.com:|ssh://git@github\.com/)([A-Za-z0-9-]{1,39})/([A-Za-z0-9._-]{1,100}?)(?:\.git)?/?$') {
        return "$($Matches[1])/$($Matches[2])"
    }
    $null
}

function Get-GuildaFinalIsoDownload {
    <#
    The official downloads the final ISO needs besides your Windows ISO and the GuildaOS release: the
    PowerShell 7 x64 MSI (GitHub releases of PowerShell/PowerShell) and the python.org full installer.
    Only the URLs are built here; stage 01 checks each file's publisher signature (Microsoft, PSF).
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)][ValidatePattern('^\d+\.\d+\.\d+$')][string]$PowerShellVersion,
        [Parameter(Mandatory)][ValidatePattern('^3\.\d{1,2}\.\d{1,2}$')][string]$PythonVersion
    )
    $ps = "PowerShell-$PowerShellVersion-win-x64.msi"
    $py = "python-$PythonVersion-amd64.exe"
    @(
        [pscustomobject]@{ Name = 'PowerShell'; FileName = $ps; Url = "https://github.com/PowerShell/PowerShell/releases/download/v$PowerShellVersion/$ps" }
        [pscustomobject]@{ Name = 'Python'; FileName = $py; Url = "https://www.python.org/ftp/python/$PythonVersion/$py" }
    )
}

function Get-GuildaFinalIsoParameter {
    <#
    The New-GuildaIso.ps1 parameters for the final ISO (ADR-0021): the profile (by default 'ask': a menu at
    the first sign-in), every bundle component, and, for a VM, the disk-wiping unattended mode. A PC keeps the interactive disk choice
    and the "press any key" prompt.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)][ValidateSet('VM', 'PC')][string]$Target,
        [Parameter(Mandatory)][string]$IsoPath,
        [Parameter(Mandatory)][string]$ExpectedSha256,
        [Parameter(Mandatory)][string]$ImageName,
        [Parameter(Mandatory)][string]$UnattendUserName,
        [Parameter(Mandatory)][string]$PowerShellMsiPath,
        [Parameter(Mandatory)][string]$ReleaseBundlePath,
        [Parameter(Mandatory)][string]$PythonInstallerPath,
        [ValidateSet('ask', 'base', 'lite', 'standard', 'full', 'business', 'gaming')][string]$ProfileName = 'ask',
        [string]$UILanguage = 'es-ES',
        [string]$BuildId = "final-$($Target.ToLowerInvariant())-$(Get-Date -Format 'yyyyMMdd-HHmm')"
    )
    $p = @{
        IsoPath = $IsoPath; ExpectedSha256 = $ExpectedSha256; ImageName = $ImageName; UnattendUserName = $UnattendUserName
        PowerShellMsiPath = $PowerShellMsiPath; ReleaseBundlePath = $ReleaseBundlePath; PythonInstallerPath = $PythonInstallerPath
        FirstLogonProfile = $ProfileName; BundleComponent = @('Runtime', 'PrivSvc', 'Shell', 'Terminal', 'Chat', 'ClaudeCode')
        UILanguage = $UILanguage; BuildId = $BuildId
    }
    if ($Target -eq 'VM') { $p.DiskMode = 'WipeDisk0'; $p.ConfirmWipeDisk0 = $true; $p.NoBootPrompt = $true }
    else { $p.DiskMode = 'Interactive' }
    $p
}

function Test-GuildaProtectedAppx {
    <# True when an Appx package name must never be removed from an image. #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Name)
    foreach ($p in $script:ProtectedAppx) { if ($Name -like $p) { return $true } }
    $false
}

function Test-GuildaProtectedFeature {
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Name)
    foreach ($p in $script:ProtectedFeatures) { if ($Name -like $p) { return $true } }
    $false
}

# =================================================================================================
# Build runner
# =================================================================================================

function Get-GuildaBuildStage {
    <# Lists the stage scripts (NN-name.ps1) in order. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$StagesRoot)
    Get-ChildItem -LiteralPath $StagesRoot -Filter '*.ps1' -File | Where-Object Name -Match '^\d{2}-[a-z0-9-]+\.ps1$' | Sort-Object Name |
        ForEach-Object { [pscustomobject]@{ Number = [int]$_.Name.Substring(0, 2); Name = $_.BaseName; Path = $_.FullName } }
}

function Invoke-GuildaBuild {
    <#
    .SYNOPSIS
        Runs the stages in order with a shared context and records the result in <WorkDir>/build.json.
    .DESCRIPTION
        Each stage script takes -Context (hashtable) and returns a result hashtable (Status, Message,
        Data). If a stage fails while the image is mounted (Context.Mounted), the image is unmounted
        with -Discard so that no half-modified WIM is left behind; the error is then rethrown.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$Context,
        [Parameter(Mandatory)][string]$StagesRoot,
        [ValidateRange(1, 99)][int]$From = 1,
        [ValidateRange(1, 99)][int]$To = 99
    )
    $report = [ordered]@{ schemaVersion = 1; buildId = $Context.BuildId; startedUtc = (Get-Date).ToUniversalTime().ToString('o'); stages = [System.Collections.Generic.List[object]]::new(); status = 'Running' }
    $reportPath = Join-Path $Context.WorkDir 'build.json'
    if (-not (Test-Path -LiteralPath $Context.WorkDir)) { $null = New-Item -ItemType Directory -Path $Context.WorkDir -Force }
    $contextPath = Join-Path $Context.WorkDir 'context.json'
    $save = {
        $report | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $reportPath -Encoding utf8
        # Plain values only (paths, index, flags) so that -Resume can continue; never the unattend secrets.
        $plain = [ordered]@{}
        foreach ($k in $Context.Keys | Sort-Object) {
            $v = $Context[$k]
            if ($k -ne 'Unattend' -and ($v -is [string] -or $v -is [int] -or $v -is [bool] -or $v -is [double])) { $plain[$k] = $v }
        }
        $plain | ConvertTo-Json | Set-Content -LiteralPath $contextPath -Encoding utf8
    }

    try {
        foreach ($stage in Get-GuildaBuildStage -StagesRoot $StagesRoot | Where-Object { $_.Number -ge $From -and $_.Number -le $To }) {
            Write-GuildaLog -Component $script:Component -Message "== $($stage.Name)"
            $started = Get-Date
            try {
                # The script is compiled here so that it runs in this module's scope (and sees its functions).
                $sb = [scriptblock]::Create((Get-Content -LiteralPath $stage.Path -Raw))
                $r = & $sb -Context $Context
                if ($r -isnot [hashtable]) { $r = @{ Status = 'Done' } }
                $entry = [ordered]@{ stage = $stage.Name; status = ($r['Status'] ?? 'Done'); message = $r['Message']; data = $r['Data']; seconds = [int]((Get-Date) - $started).TotalSeconds }
                $report.stages.Add($entry)
                Write-GuildaLog -Component $script:Component -Message "$($stage.Name): $($entry.status)$(if ($entry.message) { " - $($entry.message)" })"
            } catch {
                $report.stages.Add([ordered]@{ stage = $stage.Name; status = 'Failed'; message = $_.Exception.Message; seconds = [int]((Get-Date) - $started).TotalSeconds })
                throw
            } finally { & $save }
        }
        $report.status = 'Succeeded'
    } catch {
        $report.status = 'Failed'
        if ($Context['Mounted']) {
            Write-GuildaLog -Level Warning -Component $script:Component -Message "Discarding the mounted image at $($Context.MountDir) after the failure."
            try { Dismount-GuildaWim -MountDir $Context.MountDir -Confirm:$false; $Context.Mounted = $false }
            catch { Write-GuildaLog -Level Error -Component $script:Component -Message "Could not discard the image: $($_.Exception.Message). Run: Dismount-WindowsImage -Path '$($Context.MountDir)' -Discard; then Clear-WindowsCorruptMountPoint." }
        }
        throw
    } finally {
        $report.finishedUtc = (Get-Date).ToUniversalTime().ToString('o')
        & $save
    }
    [pscustomobject]$report
}

Export-ModuleMember -Function Get-GuildaFreeSpaceGB, Find-GuildaOscdimg, Mount-GuildaIso, Dismount-GuildaIso, Copy-GuildaDirectory,
    Get-GuildaWimImage, Export-GuildaWimImage, Mount-GuildaWim, Dismount-GuildaWim, Add-GuildaImagePackage, Get-GuildaImageAppx,
    Remove-GuildaImageAppx, Get-GuildaImageFeatureState, Disable-GuildaImageFeature, Add-GuildaImageDriver, Invoke-GuildaComponentCleanup,
    Save-GuildaDownload, Get-GuildaCertificateChain, Test-GuildaMicrosoftSignature, Test-GuildaPublisherSignature, Expand-GuildaReleaseBundle, Get-GuildaCertificateOrganization,
    Test-GuildaMicrosoftSigner, Invoke-GuildaOscdimg, Get-GuildaUpdateManifest, Get-GuildaOscdimgArgument,
    Get-GuildaFirstLogonCommand, Get-GuildaFirstLogonScript, Get-GuildaFirstLogonRunner, Get-GuildaSha256SumsEntry, Get-GuildaPythonInstallerVersion, Get-GuildaGitHubRepository,
    Get-GuildaFinalIsoDownload, Get-GuildaFinalIsoParameter, Test-GuildaProtectedAppx, Test-GuildaProtectedFeature, Get-GuildaBuildStage, Invoke-GuildaBuild
