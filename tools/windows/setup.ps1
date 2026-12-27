<#
.SYNOPSIS
  Set up the whole S21 (o1s) Linux build on Windows, from nothing.

.DESCRIPTION
  1. Checks Windows and installs what is missing: WSL2, an Arch Linux WSL
     distribution, the OpenSSH client, Android platform-tools (adb), and for
     the tethered boot either Python (tethering from Windows) or usbipd-win
     (tethering through WSL).
  2. Asks whether the tethered boot should run from Windows itself or through
     WSL.
  3. Puts the o1s-mainline repo inside WSL and runs tools/setup.sh there, which
     asks the rest (PIN, tethered or native, storage size, add-ons), installs
     the Linux build tools, fixes what it can, and builds everything.
  4. Afterwards: copies the phone SSH key to Windows, sets O1S_WSL_DISTRO and
     O1S_WSL_REPO for o1s.ps1, and for a tethered setup from Windows copies
     the root image to a Windows folder.

  It can be run again at any time: finished parts are skipped. Nothing is
  ever flashed to the phone.

.PARAMETER Distro
  WSL distribution name (default: archlinux).

.PARAMETER RepoUrl
  Git URL of the repo to build (default: the public o1s-mainline repo).

.PARAMETER ImageDir
  Windows folder for the tethered root image (default: C:\o1s).

.EXAMPLE
  Run PowerShell as administrator, then:
  powershell -ExecutionPolicy Bypass -File setup.ps1
#>
param(
    [string]$Distro = 'archlinux',
    [string]$RepoUrl = 'https://github.com/csabaikende-ctrl/o1s-mainline.git',
    [string]$ImageDir = 'C:\o1s',
    [ValidateSet('', 'windows', 'wsl')][string]$Tether = ''
)
# Native programs are judged by their exit codes: with 'Stop', Windows
# PowerShell 5.1 turns any stderr line of a native program into a fatal error.
# Cmdlets that must not fail get -ErrorAction Stop.
$ErrorActionPreference = 'Continue'
# wsl.exe prints UTF-16 unless told otherwise.
$env:WSL_UTF8 = '1'

function Say([string]$m) { Write-Host $m }
function Head([string]$m) { Write-Host ''; Write-Host "== $m" -ForegroundColor Cyan }
function Ok([string]$m) { Write-Host "  ok    $m" -ForegroundColor Green }
function Note([string]$m) { Write-Host "  ->    $m" -ForegroundColor Yellow }
function Fail([string]$m) { Write-Host ''; Write-Host "setup: $m" -ForegroundColor Red; exit 1 }
function Have([string]$n) { [bool](Get-Command $n -ErrorAction SilentlyContinue) }

function Ask-Choice([string]$q, [string]$def, [string[]]$opts) {
    while ($true) {
        $r = Read-Host "$q ($($opts -join '/')) [$def]"
        if (-not $r) { $r = $def }
        if ($opts -contains $r) { return $r }
        Say "  please answer one of: $($opts -join ', ')"
    }
}

# Run a bash script inside the distribution as root. The script goes through
# a temporary file, so no quoting crosses the Windows command line.
function Invoke-DistroScript([string]$body, [string]$user = 'root') {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('o1s-setup-' + [Guid]::NewGuid().ToString('N') + '.sh')
    try {
        [IO.File]::WriteAllText($tmp, ($body.Replace("`r`n", "`n") + "`n"), (New-Object Text.UTF8Encoding($false)))
        $lin = (& wsl.exe -d $Distro -u root -e wslpath -u $tmp | Out-String).Trim()
        if ($LASTEXITCODE -ne 0 -or -not $lin.StartsWith('/')) { Fail "WSL cannot read $tmp" }
        & wsl.exe -d $Distro -u $user -e bash -l $lin
        return $LASTEXITCODE
    } finally {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }
}

function Get-Distros {
    $out = (& wsl.exe -l -q 2>$null | Out-String)
    return @($out -replace "`0", '' -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

function Add-UserPath([string]$dir) {
    $p = [Environment]::GetEnvironmentVariable('Path', 'User')
    if (-not $p) { $p = '' }
    if (($p -split ';') -notcontains $dir) {
        [Environment]::SetEnvironmentVariable('Path', ($p.TrimEnd(';') + ';' + $dir).TrimStart(';'), 'User')
    }
    if (($env:Path -split ';') -notcontains $dir) { $env:Path = $env:Path.TrimEnd(';') + ';' + $dir }
}

# Download over HTTPS from a fixed official URL into a fresh folder.
function Get-Download([string]$url, [string]$name) {
    $d = Join-Path ([IO.Path]::GetTempPath()) ('o1s-dl-' + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $d -ErrorAction Stop | Out-Null
    $f = Join-Path $d $name
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $f -ErrorAction Stop
    return $f
}

# ---------------------------------------------------------------- checks
Head 'Windows'
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) { Fail 'run PowerShell as administrator (right-click > Run as administrator), then run setup.ps1 again' }
$build = [Environment]::OSVersion.Version.Build
if ($build -lt 19041) { Fail "Windows 10 2004 (build 19041) or newer is needed for WSL2 and the phone's USB network; this is build $build" }
Ok "Windows build $build, administrator"
$free = [math]::Floor((Get-PSDrive -Name ($env:SystemDrive.TrimEnd(':'))).Free / 1GB)
if ($free -lt 60) { Note "only $free GB free on $env:SystemDrive; the WSL build wants about 60 GB" } else { Ok "$free GB free on $env:SystemDrive" }

# ---------------------------------------------------------------- WSL
Head 'WSL2'
function Test-Wsl {
    if (-not (Have wsl.exe)) { return $false }
    & wsl.exe --status *> $null
    return ($LASTEXITCODE -eq 0)
}
if (-not (Test-Wsl)) {
    $restart = $false
    foreach ($f in 'Microsoft-Windows-Subsystem-Linux', 'VirtualMachinePlatform') {
        $st = (Get-WindowsOptionalFeature -Online -FeatureName $f -ErrorAction Stop).State
        if ($st -ne 'Enabled') {
            Note "turning on the Windows feature $f"
            $r = Enable-WindowsOptionalFeature -Online -FeatureName $f -All -NoRestart -ErrorAction Stop
            if ($r.RestartNeeded) { $restart = $true }
        }
    }
    if ($restart) {
        Say ''
        Say 'Windows features for WSL were turned on. Restart Windows, then run setup.ps1 again (it continues).'
        exit 3
    }
    if (-not (Test-Wsl)) {
        Note 'installing WSL'
        & wsl.exe --install --no-distribution *> $null
    }
    if (-not (Test-Wsl)) {
        # The inbox wsl.exe cannot always install WSL itself (for example over
        # SSH or on Windows Server): use Microsoft's own WSL package instead.
        Note 'installing the WSL package from github.com/microsoft/WSL'
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $rel = Invoke-RestMethod -UseBasicParsing -Uri 'https://api.github.com/repos/microsoft/WSL/releases/latest' -ErrorAction Stop
        $asset = $rel.assets | Where-Object { $_.name -match '^wsl\.[0-9.]+\.x64\.msi$' } | Select-Object -First 1
        if (-not $asset -or $asset.browser_download_url -notlike 'https://github.com/microsoft/WSL/releases/download/*') { Fail 'no WSL x64 package in the latest microsoft/WSL release' }
        $msi = Get-Download $asset.browser_download_url $asset.name
        $sig = Get-AuthenticodeSignature -LiteralPath $msi
        if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') {
            Fail "the WSL package is not signed by Microsoft ($($sig.Status)); not installing it"
        }
        $p = Start-Process -Wait -PassThru -FilePath msiexec.exe -ArgumentList '/i', "`"$msi`"", '/qn', '/norestart'
        Remove-Item -LiteralPath (Split-Path -Parent $msi) -Recurse -Force
        if ($p.ExitCode -eq 3010) { Say ''; Say 'WSL was installed. Restart Windows, then run setup.ps1 again (it continues).'; exit 3 }
        if ($p.ExitCode -ne 0) { Fail "the WSL package install failed (msiexec exit $($p.ExitCode))" }
        $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
    }
    if (-not (Test-Wsl)) { Fail 'WSL still does not work (wsl --status fails). Restart Windows and run setup.ps1 again.' }
}
& wsl.exe --update *> $null
& wsl.exe --set-default-version 2 *> $null
Ok 'WSL2 installed and up to date'

if ((Get-Distros) -notcontains $Distro) {
    Note "installing the $Distro WSL distribution (from Microsoft's WSL catalog)"
    & wsl.exe --install -d $Distro --no-launch
    # "already exists" after an interrupted earlier run: fine if it is listed now.
    if ($LASTEXITCODE -ne 0 -and (Get-Distros) -notcontains $Distro) { Fail "installing $Distro failed (see above)" }
    if ((Get-Distros) -notcontains $Distro) {
        # Older WSL registers the distribution on its first start.
        & wsl.exe -d $Distro -u root -e true
    }
    if ((Get-Distros) -notcontains $Distro) { Fail "$Distro is still not listed by wsl -l" }
}
Ok "distribution $Distro"

Note 'preparing the distribution: systemd, pacman keys, git'
$rc = Invoke-DistroScript @'
set -e
if ! grep -q '^systemd=true' /etc/wsl.conf 2>/dev/null; then
  if grep -q '^\[boot\]' /etc/wsl.conf 2>/dev/null; then
    sed -i '/^\[boot\]/a systemd=true' /etc/wsl.conf
  else
    printf '\n[boot]\nsystemd=true\n' >> /etc/wsl.conf
  fi
  echo WSL-RESTART
fi
if [ ! -s /etc/pacman.d/gnupg/pubring.gpg ] && [ ! -s /etc/pacman.d/gnupg/pubring.kbx ]; then
  pacman-key --init
  pacman-key --populate archlinux
fi
pacman -Sy --needed --noconfirm archlinux-keyring >/dev/null
pacman -Su --needed --noconfirm git sudo
'@
if ($rc -ne 0) { Fail 'preparing the distribution failed (see above)' }
& wsl.exe --terminate $Distro | Out-Null
Ok 'distribution ready (systemd on)'

# ---------------------------------------------------------------- tether choice + Windows tools
Head 'Tethered boot from Windows'
Say '  windows: Windows serves the Linux disk itself (no usbipd; recommended)'
Say '  wsl:     the phone is passed into WSL with usbipd-win'
if (-not $Tether) { $Tether = Ask-Choice 'Tether from Windows or through WSL?' 'windows' @('windows', 'wsl') }

$cap = Get-WindowsCapability -Online | Where-Object { $_.Name -like 'OpenSSH.Client*' } | Select-Object -First 1
if ($cap -and $cap.State -ne 'Installed') {
    Note 'installing the OpenSSH client'
    Add-WindowsCapability -Online -Name $cap.Name -ErrorAction Stop | Out-Null
}
if (-not (Have ssh)) { Add-UserPath "$env:WINDIR\System32\OpenSSH" }
if (-not (Have ssh)) { Fail 'the OpenSSH client is still missing (Settings > System > Optional features > OpenSSH Client)' }
Ok 'OpenSSH client'

# adb, for copying your phone's boot/recovery/firmware (WSL calls adb.exe).
$pt = Join-Path $ImageDir 'platform-tools'
if (-not (Have adb.exe)) {
    if (Test-Path (Join-Path $pt 'adb.exe')) { Add-UserPath $pt }
    else {
        Note 'installing Android platform-tools (adb) from Google'
        $z = Get-Download 'https://dl.google.com/android/repository/platform-tools-latest-windows.zip' 'platform-tools.zip'
        New-Item -ItemType Directory -Force -Path $ImageDir | Out-Null
        Expand-Archive -LiteralPath $z -DestinationPath $ImageDir -Force -ErrorAction Stop
        Remove-Item -LiteralPath (Split-Path -Parent $z) -Recurse -Force
        Add-UserPath $pt
    }
}
if (-not (Have adb.exe)) { Fail 'adb.exe still not found' }
Ok 'adb (Android platform-tools)'

function Get-RealPython {
    foreach ($n in 'py', 'python') {
        $c = Get-Command $n -ErrorAction SilentlyContinue
        if ($c -and $c.Source -notlike '*WindowsApps*') {
            $a = @(); if ($n -eq 'py') { $a = @('-3') }
            & $c.Source @a -c 'import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)' 2>$null
            if ($LASTEXITCODE -eq 0) { return $c.Source }
        }
    }
    return $null
}

if ($Tether -eq 'windows') {
    if (-not (Get-RealPython)) {
        Note 'installing Python 3 (python.org) for the disk server'
        $done = $false
        if (Have winget) {
            & winget install -e --id Python.Python.3.12 --scope machine --silent --accept-package-agreements --accept-source-agreements
            $done = ($LASTEXITCODE -eq 0)
        }
        if (-not $done) {
            $exe = Get-Download 'https://www.python.org/ftp/python/3.12.8/python-3.12.8-amd64.exe' 'python-3.12.8-amd64.exe'
            $sig = Get-AuthenticodeSignature -LiteralPath $exe
            if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'Python Software Foundation') {
                Fail 'the Python installer is not signed by the Python Software Foundation; not running it'
            }
            Start-Process -Wait -FilePath $exe -ArgumentList '/quiet', 'InstallAllUsers=1', 'PrependPath=1', 'Include_launcher=1'
            Remove-Item -LiteralPath (Split-Path -Parent $exe) -Recurse -Force
        }
        $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
    }
    if (-not (Get-RealPython)) { Fail 'Python 3 is still not found' }
    Ok 'Python 3'
} else {
    if (-not (Have usbipd)) {
        Note 'installing usbipd-win'
        if (Have winget) { & winget install -e --id dorssel.usbipd-win --silent --accept-package-agreements --accept-source-agreements }
        $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
        if (-not (Have usbipd) -and (Test-Path 'C:\Program Files\usbipd-win\usbipd.exe')) { Add-UserPath 'C:\Program Files\usbipd-win' }
    }
    if (-not (Have usbipd)) { Fail 'usbipd-win is missing: install it from https://github.com/dorssel/usbipd-win/releases and run setup.ps1 again' }
    Ok 'usbipd-win'
}

# ---------------------------------------------------------------- repo in WSL
Head 'o1s-mainline repo inside WSL'
$rc = Invoke-DistroScript ("set -e`ncd ~`nif [ -d o1s-mainline/.git ]; then git -C o1s-mainline pull --ff-only || echo 'keeping local changes'; else git clone '" + $RepoUrl.Replace("'", '') + "' o1s-mainline; fi`ngit -C o1s-mainline log --oneline -1")
if ($rc -ne 0) { Fail 'getting the repo failed (see above)' }
$repoLin = '/root/o1s-mainline'
Ok "repo at $repoLin in $Distro"

# ---------------------------------------------------------------- build in WSL
Head 'Build (inside WSL: tools/setup.sh)'
Say '  The rest is asked inside WSL: your PIN, tethered or native, storage, add-ons.'
Say '  Long steps (kernel, root image, GPU driver) can take hours; it continues if restarted.'
$env:WSLENV = 'SETUP_HOST/u:SETUP_WIN_TETHER/u'
$env:SETUP_HOST = 'wsl'
$env:SETUP_WIN_TETHER = $Tether
for ($i = 0; $i -lt 3; $i++) {
    & wsl.exe -d $Distro -u root --cd $repoLin -e bash -l tools/setup.sh
    $rc = $LASTEXITCODE
    if ($rc -ne 3) { break }
    Note 'restarting WSL once (systemd), then continuing'
    & wsl.exe --terminate $Distro | Out-Null
}
if ($rc -ne 0) { Fail "tools/setup.sh stopped (exit $rc). Fix what it says, then run setup.ps1 again: it continues." }

# ---------------------------------------------------------------- Windows side
Head 'Windows side'
[Environment]::SetEnvironmentVariable('O1S_WSL_DISTRO', $Distro, 'User'); $env:O1S_WSL_DISTRO = $Distro
[Environment]::SetEnvironmentVariable('O1S_WSL_REPO', $repoLin, 'User'); $env:O1S_WSL_REPO = $repoLin
Ok "O1S_WSL_DISTRO=$Distro, O1S_WSL_REPO=$repoLin (for o1s.ps1)"

$sshDir = Join-Path $env:USERPROFILE '.ssh'
$key = Join-Path $sshDir 'o1s_phone'
if (-not (Test-Path -LiteralPath $key)) {
    New-Item -ItemType Directory -Force -Path $sshDir | Out-Null
    $winSsh = (& wsl.exe -d $Distro -u root -e wslpath -u $sshDir | Out-String).Trim()
    & wsl.exe -d $Distro -u root -e cp /root/.ssh/o1s_phone /root/.ssh/o1s_phone.pub "$winSsh/"
    if ($LASTEXITCODE -ne 0) { Fail 'copying the SSH key from WSL failed' }
    # OpenSSH refuses a private key that others can read.
    & icacls $key /inheritance:r /grant:r "$($env:USERNAME):F" | Out-Null
}
Ok "SSH key $key"

$answers = (& wsl.exe -d $Distro -u root -e cat "$repoLin/artifacts/setup/answers" | Out-String)
$mode = if ($answers -match 'SETUP_MODE=native') { 'native' } else { 'tethered' }
$o1s = "\\wsl.localhost\$Distro$($repoLin -replace '/', '\')\tools\windows\o1s.ps1"
if ($mode -eq 'tethered' -and $Tether -eq 'windows') {
    $img = Join-Path $ImageDir 'rootfs-o1s.img'
    $src = "\\wsl.localhost\$Distro$($repoLin -replace '/', '\')\artifacts\rootfs-o1s.img"
    if ((Test-Path -LiteralPath $img) -and (Test-Path -LiteralPath $src) -and
        (Get-Item -LiteralPath $src).LastWriteTime -gt (Get-Item -LiteralPath $img).LastWriteTime) {
        # Never replaced silently: the overlay next to it holds the phone's changes.
        Note "the image in WSL is newer than $img. To use the new one, delete $img and its .ovl.idx/.ovl.dat files (the phone's changes in them are lost), then run setup.ps1 again."
    }
    if (-not (Test-Path -LiteralPath $img)) {
        Note "copying the root image to $img (sparse; only the used part takes space)"
        New-Item -ItemType Directory -Force -Path $ImageDir | Out-Null
        & powershell -NoProfile -ExecutionPolicy Bypass -File $o1s image-import $src $img
        if ($LASTEXITCODE -ne 0) { Fail 'copying the root image failed' }
    }
    Ok "root image $img"
}

Head 'Done'
if ($mode -eq 'tethered') {
    Say '  1. Flash once with Brokkr (https://github.com/Gabriel2392/Brokkr), AP slot only:'
    Say "     \\wsl.localhost\$Distro$($repoLin -replace '/', '\')\artifacts\odin\o1s-recovery-tethered.tar.md5"
    if ($Tether -eq 'windows') {
        Say '  2. Plug the phone in and run, in PowerShell as administrator:'
        Say "     powershell -ExecutionPolicy Bypass -File `"$o1s`" tether $ImageDir\rootfs-o1s.img"
    } else {
        Say '  2. Follow docs/WSL.md section 4 (usbipd attach, then tether-root.sh in WSL).'
    }
    Say '  3. Hold Volume Up + Power on the phone; log in with your PIN.'
    Say '  4. With the tether still running, in a second window:'
    if ($Tether -eq 'windows') { Say "     powershell -ExecutionPolicy Bypass -File `"$o1s`" finish" }
    else { Say "     wsl -d $Distro --cd $repoLin -e bash -l tools/setup.sh finish" }
} else {
    $nat = "\\wsl.localhost\$Distro$($repoLin -replace '/', '\')\artifacts\native"
    Say '  Phone copy (shrunk, open in Explorer):'
    Say "     $nat\"
    Say '  1. Boot Android, turn on USB debugging, plug the phone in and copy both:'
    Say "     adb push `"$nat\rootfs.img`" `"$nat\recovery-o1s-native.img`" /sdcard/Download/"
    Say '     The phone needs about twice the image size + 1 GB free while installing.'
    Say '  2. In the S21 Linux Helper app: Install Linux (pick rootfs.img and the'
    Say '     storage size), Flash Linux kernel (pick recovery-o1s-native.img),'
    Say '     Quickboot to Linux. Then delete the two files in Download.'
    Say '  More: docs/USER-GUIDE.md, "Native install".'
}
exit 0
