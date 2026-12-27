<#
.SYNOPSIS
  Every o1s command from Windows PowerShell.

.DESCRIPTION
  One entry point for Windows. Phone commands talk to the phone directly with
  Windows' own ssh/scp and run the same phone-side files (tools\phone\*.sh)
  as the Linux scripts. Tethered boot runs natively (o1s-tether.ps1). Build
  commands need a Linux build environment (the kernel and the Arch root
  filesystem cannot be built on Windows itself), so they run inside WSL2,
  started from here.

  Run without arguments for the command list:
    powershell -ExecutionPolicy Bypass -File tools\windows\o1s.ps1

  Settings (environment variables, all optional):
    O1S_PHONE       phone SSH target          (default user@10.21.0.2)
    O1S_KEY         SSH private key           (default %USERPROFILE%\.ssh\o1s_phone)
    O1S_WSL_DISTRO  WSL distribution to build in (default: WSL's default one)
    O1S_WSL_REPO    repo folder inside WSL    (default: ~/o1s-mainline)
#>
$ErrorActionPreference = 'Stop'
$Tools = Split-Path -Parent $PSScriptRoot
$Repo = Split-Path -Parent $Tools
$Phone = if ($env:O1S_PHONE) { $env:O1S_PHONE } else { 'user@10.21.0.2' }
$Key = if ($env:O1S_KEY) { $env:O1S_KEY } else { Join-Path $env:USERPROFILE '.ssh\o1s_phone' }
$SshOpt = @('-i', $Key, '-o', 'IdentitiesOnly=yes', '-o', 'ConnectTimeout=10')

function Fail([string]$msg) { Write-Host "o1s: $msg" -ForegroundColor Red; exit 1 }

# Quote one word for the phone's shell: 'it'\''s'. Only single quotes are
# used, because Windows PowerShell 5.1 mangles double quotes inside arguments
# of native programs.
function Q([string]$s) { "'" + ($s -replace "'", "'\''") + "'" }

function Need-Tool([string]$name, [string]$hint) {
    if (-not (Get-Command $name -ErrorAction SilentlyContinue)) { Fail "$name not found. $hint" }
}

function Need-Key {
    Need-Tool ssh 'Install the OpenSSH client: Settings > System > Optional features > OpenSSH Client.'
    if (-not (Test-Path -LiteralPath $Key)) { Fail "no SSH key $Key. Run: o1s.ps1 setup-key" }
}

function Invoke-Ssh {
    param([string]$Command, [switch]$Tty)
    # Not captured on purpose: callers read $LASTEXITCODE. Capturing would also
    # swallow sudo's PIN prompt, which has no newline.
    # -n for non-interactive calls: Windows' ssh.exe otherwise waits for its
    # input to close and never returns.
    $a = @() + $SshOpt
    if ($Tty) { $a += '-t' } else { $a += '-n' }
    if ($Command) { & ssh @a $Phone $Command } else { & ssh @a $Phone }
}

# Copy a file or folder to $dst, turning CRLF into LF in every text file.
# Scripts that reach the phone with CRLF fail with "$'\r': command not found".
function Copy-Normalized([string]$src, [string]$dst) {
    if (Test-Path -LiteralPath $src -PathType Container) {
        $d = Join-Path $dst (Split-Path -Leaf $src)
        New-Item -ItemType Directory -Force -Path $d | Out-Null
        foreach ($c in Get-ChildItem -LiteralPath $src -Force) { Copy-Normalized $c.FullName $d }
        return
    }
    $bytes = [System.IO.File]::ReadAllBytes($src)
    $out = Join-Path $dst (Split-Path -Leaf $src)
    $probe = [Math]::Min($bytes.Length, 8192)
    $binary = $false
    for ($i = 0; $i -lt $probe; $i++) { if ($bytes[$i] -eq 0) { $binary = $true; break } }
    if (-not $binary -and $bytes.Length -gt 0) {
        $ms = New-Object System.IO.MemoryStream
        for ($i = 0; $i -lt $bytes.Length; $i++) {
            if ($bytes[$i] -eq 13 -and ($i + 1) -lt $bytes.Length -and $bytes[$i + 1] -eq 10) { continue }
            $ms.WriteByte($bytes[$i])
        }
        $bytes = $ms.ToArray()
    }
    [System.IO.File]::WriteAllBytes($out, $bytes)
}

# The PowerShell twin of phone_run in tools/lib/phone.sh: copy
# tools\phone\<Payload> and -Files to a fresh private folder on the phone,
# run it with bash (as root with -Sudo; sudo asks for the PIN here), delete
# the folder again, and return the payload's exit code.
function Invoke-Payload {
    param([string]$Payload, [string[]]$Files = @(), [string[]]$Arguments = @(),
          [switch]$Sudo, [hashtable]$Env = @{})
    Need-Key
    Need-Tool scp 'Install the OpenSSH client (Optional features > OpenSSH Client).'
    $p = Join-Path $Tools "phone\$Payload"
    if (-not (Test-Path -LiteralPath $p)) { Fail "missing tools\phone\$Payload" }
    foreach ($f in $Files) { if (-not (Test-Path -LiteralPath $f)) { Fail "missing $f" } }

    $stage = Join-Path ([System.IO.Path]::GetTempPath()) ('o1s-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $stage | Out-Null
    try {
        Copy-Normalized $p $stage
        foreach ($f in $Files) { Copy-Normalized (Resolve-Path -LiteralPath $f).Path $stage }

        $dir = (& ssh -n @SshOpt $Phone 'mktemp -d ~/.o1s-run.XXXXXX' | Out-String).Trim()
        if ($LASTEXITCODE -ne 0 -or $dir -notmatch '/\.o1s-run\.[A-Za-z0-9]+$') {
            Fail "cannot reach $Phone over SSH (is the phone booted and the tether running?)"
        }
        $items = @(Get-ChildItem -LiteralPath $stage -Force | ForEach-Object { $_.FullName })
        & scp -q -r @SshOpt @items "${Phone}:$dir/"
        if ($LASTEXITCODE -ne 0) { Fail 'copying to the phone failed' }

        $envs = ''
        foreach ($k in $Env.Keys) { $envs += ' ' + (Q "$k=$($Env[$k])") }
        if ($envs) { $envs = 'env' + $envs }
        $argText = ''
        foreach ($a in $Arguments) { $argText += ' ' + (Q $a) }
        $s = if ($Sudo) { 'sudo ' } else { '' }
        $cmd = 'cd ' + (Q $dir) + ' && ' + $s + $envs + ' bash ./' + (Q $Payload) + $argText +
               '; rc=$?; cd; rm -rf -- ' + (Q $dir) + '; exit $rc'
        Invoke-Ssh -Command $cmd -Tty
    } finally {
        Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ---- build tree: where the built kernel, modules and artifacts live ----
function Get-WslDistro {
    if ($env:O1S_WSL_DISTRO) { return $env:O1S_WSL_DISTRO }
    if ($PSScriptRoot -match '^\\\\wsl(\.localhost|\$)\\([^\\]+)\\') { return $Matches[2] }
    return ''
}

function Get-WslRepo {
    if ($env:O1S_WSL_REPO) { return $env:O1S_WSL_REPO }
    if ($PSScriptRoot -match '^\\\\wsl(\.localhost|\$)\\[^\\]+(\\.*)\\tools\\windows$') {
        return ($Matches[2] -replace '\\', '/')
    }
    return '~/o1s-mainline'
}

# Run a bash command inside WSL. The command goes through a temporary script
# file, not the command line: "wsl -- ..." re-parses the line in the user's
# Linux shell (expanding $VARS there), and Windows PowerShell 5.1 mangles
# double quotes in native arguments. Only plain paths cross the command line.
function Invoke-Wsl([string]$Command) {
    Need-Tool wsl 'Install WSL2 first: see docs/WSL.md.'
    $d = Get-WslDistro
    $a = @()
    if ($d) { $a += @('-d', $d) }
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('o1s-wsl-' + [Guid]::NewGuid().ToString('N') + '.sh')
    try {
        $body = $Command.Replace("`r`n", "`n") + "`n"
        [IO.File]::WriteAllText($tmp, $body, (New-Object Text.UTF8Encoding($false)))
        $lin = (& wsl.exe @a -e wslpath -u $tmp | Out-String).Trim()
        if ($LASTEXITCODE -ne 0 -or -not $lin.StartsWith('/')) {
            Fail "WSL cannot see $tmp (is the distribution installed and running? try: wsl -l -v)"
        }
        & wsl.exe @a -e bash -l $lin
    } finally {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }
}

# The repo path for a WSL shell command: ~/ stays unquoted so it expands.
function Wsl-RepoArg {
    $r = Get-WslRepo
    if ($r -eq '~') { return '~' }
    if ($r.StartsWith('~/')) { return '~/' + (Q $r.Substring(2)) }
    return (Q $r)
}

# Windows path of the build tree: this repo if it has build output, else the
# repo inside WSL (\\wsl.localhost\<distro>\...).
$script:BuildRoot = $null
function Get-BuildRoot {
    if ($script:BuildRoot) { return $script:BuildRoot }
    if ((Test-Path (Join-Path $Repo 'artifacts')) -or (Test-Path (Join-Path $Repo 'linux\Makefile'))) {
        $script:BuildRoot = $Repo; return $Repo
    }
    $repo = Get-WslRepo
    $win = (Invoke-Wsl ('cd ' + (Wsl-RepoArg) + ' 2>/dev/null && wslpath -w "$(pwd)"') | Out-String)
    $win = ($win -split "`n" | Where-Object { $_.Trim() } | Select-Object -Last 1)
    if (-not $win -or -not (Test-Path -LiteralPath $win.Trim())) {
        Fail "no build output here and no repo at $repo in WSL (set O1S_WSL_REPO)"
    }
    $script:BuildRoot = $win.Trim(); return $script:BuildRoot
}

function Build-File([string]$rel) {
    $p = Join-Path (Get-BuildRoot) $rel
    if (-not (Test-Path -LiteralPath $p)) { Fail "missing $p (build it first)" }
    return $p
}

# Run one of the repo's Linux build scripts inside WSL.
function Invoke-Build([string]$script, [string[]]$rest) {
    $repo = Get-WslRepo
    $argText = ''
    foreach ($a in $rest) { $argText += ' ' + (Q $a) }
    Write-Host "== in WSL ($repo): tools/$script$argText"
    Invoke-Wsl ('cd ' + (Wsl-RepoArg) + ' && ' + 'tools/' + (Q $script) + $argText)
}

function Show-Help {
@'
o1s.ps1 COMMAND [ARGS]                (Windows; see docs/WINDOWS.md)

Phone setup and access (needs the phone booted and reachable):
  setup-key                 make %USERPROFILE%\.ssh\o1s_phone and copy it to the phone (asks the PIN)
  ssh                       open a shell on the phone
  run PROGRAM [ARGS]        start a program on the phone's screen (Ctrl-C stops)
  reboot                    reboot the phone (asks the PIN)
  record [NAME]             record the phone screen to %USERPROFILE%\phone-NAME.mkv
  perf [SECS]               display refresh, GPU and CPU clocks

Tethered boot (native Windows, administrator PowerShell):
  tether IMAGE              serve the root image to the phone (o1s-tether.ps1)
  image-import SRC DEST     copy a raw image without its empty space
  image-info IMAGE          show how much the phone changed (overlay)
  image-merge IMAGE         write the overlay into the image

Install and fix on the phone (each asks the PIN once):
  install-thermald | install-bt-address | install-charging | install-autobrightness
  install-reboot-android | fix-wireless-rebind | shell-fix
  finish                    after the first boot: key + sensor hub + thermal + BT address
  install-sensorhub         sensor hub driver, lhd runtime and boot service
  addon denial|droidloom [--no-gapps]   add-on installer run on the phone
  steam                     Steam (STEAM_FEX=0 for native ARM64 games only)
  mesa-x11 [rollback]       rebuild the G78 Mesa on the phone with X11 support
  panvk deps|build|follow|status|install|test|remove   experimental Vulkan

Tests and diagnostics:
  vibrator | speakers [enable] | dvfs on|smooth|enable|disable
  charger-status | audio-debug | cam-probe [apply] | sensorhub-test
  pull-stock-tee            copy TEE/fingerprint files from stock Lineage (adb)

Build (runs inside WSL2; see docs/WSL.md):
  check-host | build-kernel | build-recovery | build-rootfs | build-busybox
  add-denial | add-droidloom | add-mesa | grow-image
  merge-native [IMG [OVL]]  shrunk phone copy for the native install
  pack-odin | test-qemu | make-release | check-release | sync-modules
  apply-patches | helper-apk
  wsl SCRIPT [ARGS]         any other tools/SCRIPT inside WSL
'@ | Write-Host
}

# ---- commands ----
if ($args.Count -eq 0) { Show-Help; exit 0 }
$cmd = $args[0]
$rest = @()
if ($args.Count -gt 1) { $rest = @($args[1..($args.Count - 1)] | ForEach-Object { [string]$_ }) }
$rc = 0

switch ($cmd) {
    'help' { Show-Help }

    'setup-key' {
        Need-Tool ssh-keygen 'Install the OpenSSH client (Optional features > OpenSSH Client).'
        if (-not (Test-Path -LiteralPath $Key)) {
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Key) | Out-Null
            # Empty passphrase: '""' is how an empty argument reaches ssh-keygen from PowerShell 5.1.
            & ssh-keygen -t ed25519 -f $Key -N '""' -C 'o1s-phone'
            if ($LASTEXITCODE -ne 0) { Fail 'ssh-keygen failed' }
        }
        Write-Host "== copying the key to $Phone (asks the phone user's PIN)"
        Get-Content -LiteralPath "$Key.pub" |
            & ssh -o ConnectTimeout=10 $Phone "umask 077; mkdir -p ~/.ssh && tr -d '\r' >> ~/.ssh/authorized_keys && echo key installed"
        $rc = $LASTEXITCODE
    }
    'finish' {
        # After the first Linux boot (tools/windows/setup.ps1 points here):
        # key, sensor hub, thermal throttling, Wi-Fi rebind fix, Bluetooth address.
        $rc = 0
        if (-not (Test-Path -LiteralPath $Key) -or -not (Test-Path -LiteralPath "$Key.pub")) { Fail "no SSH key $Key (run setup.ps1 or o1s.ps1 setup-key)" }
        & ssh -n -o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new -o IdentitiesOnly=yes -i $Key $Phone true 2>$null
        if ($LASTEXITCODE -ne 0) { & $PSCommandPath setup-key; if ($LASTEXITCODE -ne 0) { Fail 'copying the key failed' } }
        foreach ($c in 'install-sensorhub', 'install-thermald', 'fix-wireless-rebind', 'install-bt-address') {
            Write-Host "== $c (the phone's sudo password is your PIN)"
            & $PSCommandPath $c
            if ($LASTEXITCODE -ne 0) { Write-Host "o1s: $c failed (see above)" -ForegroundColor Yellow; $rc = 1 }
        }
        if ($rc -eq 0) { Write-Host '== done; reboot the phone once so everything starts cleanly' }
    }
    'ssh' { Need-Key; Invoke-Ssh -Command '' -Tty; $rc = $LASTEXITCODE }
    'reboot' { Need-Key; Invoke-Ssh -Command 'sudo reboot' -Tty; $rc = $LASTEXITCODE }
    'run' {
        Need-Key
        if ($rest.Count -eq 0) { Fail 'usage: o1s.ps1 run PROGRAM [ARGS]' }
        $c = ($rest | ForEach-Object { Q $_ }) -join ' '
        Invoke-Ssh -Tty -Command ('export XDG_RUNTIME_DIR=/run/user/$(id -u) WAYLAND_DISPLAY=wayland-1 ' +
            'LD_LIBRARY_PATH=/opt/mesa-g78/lib GBM_BACKENDS_PATH=/opt/mesa-g78/lib/gbm ' +
            '__EGL_VENDOR_LIBRARY_FILENAMES=/opt/mesa-g78/share/glvnd/egl_vendor.d/50_mesa.json ' +
            'SDL_VIDEODRIVER=wayland; exec ' + $c); $rc = $LASTEXITCODE
    }
    'record' {
        Need-Key
        $name = if ($rest.Count) { $rest[0] } else { Get-Date -Format 'yyyyMMdd-HHmmss' }
        $out = Join-Path $env:USERPROFILE "phone-$name.mkv"
        Invoke-Ssh -Command 'command -v wf-recorder >/dev/null'
        if ($LASTEXITCODE -ne 0) {
            Fail "wf-recorder is missing on the phone: o1s.ps1 ssh, then: sudo pacman -S wf-recorder"
        }
        Write-Host '== recording (Ctrl-C to stop)'
        # Over-sized geometry on purpose: wf-recorder rejects it and records the
        # whole 1080x2400 output (its own region math is wrong on Denial).
        Invoke-Ssh -Tty -Command ('XDG_RUNTIME_DIR=/run/user/$(id -u) WAYLAND_DISPLAY=wayland-1 ' +
            'wf-recorder -g ''0,0 9999x9999'' -f /tmp/o1s-rec.mkv 2>&1 | grep -vE ''^\[|Invalid region|selected region''')
        Start-Sleep -Seconds 1
        & scp -q @SshOpt "${Phone}:/tmp/o1s-rec.mkv" $out
        if ($LASTEXITCODE -eq 0) { Invoke-Ssh -Command 'rm -f /tmp/o1s-rec.mkv' | Out-Null; Write-Host "== saved $out" } else { $rc = 1 }
    }
    'perf' {
        $secs = if ($rest.Count) { $rest[0] } else { '3' }
        Invoke-Payload -Payload perf.sh -Env @{ SECS = $secs }; $rc = $LASTEXITCODE
    }

    'tether' {
        if ($rest.Count -lt 1) { Fail 'usage: o1s.ps1 tether IMAGE [-NoInternet]' }
        # Hashtable splatting: with an array, '-Image' would arrive as a plain value.
        $a = @{ Image = $rest[0] }
        if ($rest -contains '-NoInternet') { $a['NoInternet'] = $true }
        & (Join-Path $PSScriptRoot 'o1s-tether.ps1') @a
        $rc = $LASTEXITCODE
    }
    { $_ -in 'image-import', 'image-info', 'image-merge' } {
        $py = Get-Command py -ErrorAction SilentlyContinue
        $pyArgs = @()
        if ($py) { $pyArgs = @('-3') } else { $py = Get-Command python -ErrorAction SilentlyContinue }
        if (-not $py) { Fail 'Python 3 not found: winget install Python.Python.3.12' }
        $sub = $cmd.Substring(6)
        & $py.Source @pyArgs (Join-Path $Tools 'o1s-nbd-server.py') $sub @rest
        $rc = $LASTEXITCODE
    }

    'install-thermald' { Invoke-Payload install-thermald.sh -Sudo -Files @((Join-Path $Repo 'rootfs\o1s-thermald')); $rc = $LASTEXITCODE }
    'install-bt-address' { Invoke-Payload install-bt-address.sh -Sudo -Files @((Join-Path $Repo 'rootfs\o1s-bt-address')); $rc = $LASTEXITCODE }
    'fix-wireless-rebind' { Invoke-Payload fix-wireless-rebind.sh -Sudo -Files @((Join-Path $Repo 'rootfs\o1s-wireless-rebind')); $rc = $LASTEXITCODE }
    'install-charging' {
        $c = Join-Path $Tools 'charging'
        Invoke-Payload install-charging.sh -Sudo -Files @((Join-Path $c 'o1s-charge-limits'),
            (Join-Path $c 'o1s-charge-limits.service'), (Join-Path $c '82-o1s-charger.rules')); $rc = $LASTEXITCODE
    }
    'install-autobrightness' {
        $a = Join-Path $Tools 'autobrightness'
        Invoke-Payload install-desktop-app.sh -Sudo -Arguments @('o1s-autobrightness', 'o1s-autobrightness.desktop') `
            -Files @((Join-Path $a 'o1s-autobrightness'), (Join-Path $a 'o1s-autobrightness.desktop')); $rc = $LASTEXITCODE
        if ($rc -eq 0) { Invoke-Ssh -Command 'echo auto brightness is now: $(o1s-autobrightness status)' }
    }
    'install-reboot-android' {
        $r = Join-Path $Tools 'reboot-android'
        Invoke-Payload install-desktop-app.sh -Sudo -Arguments @('o1s-reboot', 'o1s-reboot-android.desktop') `
            -Files @((Join-Path $r 'o1s-reboot'), (Join-Path $r 'o1s-reboot-android.desktop')); $rc = $LASTEXITCODE
    }
    'shell-fix' { Invoke-Payload shell-fix.sh -Sudo -Files @((Join-Path $Tools 'shell-fix\shell-select-payload.sh')); $rc = $LASTEXITCODE }
    'install-sensorhub' {
        Need-Key
        $b = Get-BuildRoot
        $stage = Join-Path ([System.IO.Path]::GetTempPath()) ('o1s-' + [guid]::NewGuid().ToString('N'))
        $si = Join-Path $stage 'sensorhub-install'
        New-Item -ItemType Directory -Force -Path $si | Out-Null
        try {
            Copy-Normalized (Build-File 'linux\drivers\sensorhub\brcm\broadcom-sensorhub.ko') $si
            Copy-Normalized (Build-File 'artifacts\android-lhd-root') $si
            Rename-Item (Join-Path $si 'android-lhd-root') 'lhd-root'
            foreach ($f in 'o1s-sensorhub-prepare', 'o1s-sensorhub-enable', 'o1s-sensorhub.service', '81-o1s-accel.rules', 'install-on-phone.sh') {
                Copy-Normalized (Join-Path $Tools "sensorhub\$f") $si
            }
            Invoke-Ssh -Command 'rm -rf ~/sensorhub-install' | Out-Null
            & scp -q -r @SshOpt $si "${Phone}:sensorhub-install"
            if ($LASTEXITCODE -ne 0) { Fail 'copying to the phone failed' }
            # install-on-phone.sh expects /home/user/sensorhub-install.
            Invoke-Ssh -Tty -Command 'sudo sh /home/user/sensorhub-install/install-on-phone.sh'; $rc = $LASTEXITCODE
        } finally { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
    }
    'sensorhub-test' {
        Need-Key
        $rt = Build-File 'artifacts\android-lhd-root'
        $secs = if ($env:SECS) { $env:SECS } else { '60' }
        $out = Join-Path (Get-BuildRoot) ('artifacts\sensorhub-linux\' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
        $stage = Join-Path ([System.IO.Path]::GetTempPath()) ('o1s-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $stage | Out-Null
        try {
            Copy-Normalized $rt $stage
            Rename-Item (Join-Path $stage 'android-lhd-root') 'lhd-root'
            Copy-Normalized (Join-Path $Tools 'sensorhub\phone-run.sh') $stage
            Write-Host '== copying the lhd runtime to the phone'
            Invoke-Ssh -Command 'rm -rf ~/lhd-root' | Out-Null
            & scp -q -r @SshOpt (Join-Path $stage 'lhd-root') "${Phone}:lhd-root"
            & scp -q @SshOpt (Join-Path $stage 'phone-run.sh') "${Phone}:sensorhub-run.sh"
            Write-Host '== running on the phone (PIN needed)'
            Invoke-Ssh -Tty -Command ("sudo SECS=$([int]$secs) sh /home/user/sensorhub-run.sh"); $rc = $LASTEXITCODE
            New-Item -ItemType Directory -Force -Path $out | Out-Null
            & scp -q -r @SshOpt "${Phone}:/var/log/lhd/*" "$out\"
            Write-Host "saved in $out"
        } finally { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
    }
    'addon' {
        if ($rest.Count -lt 1 -or $rest[0] -notin 'denial', 'droidloom') { Fail 'usage: o1s.ps1 addon denial | droidloom [--no-gapps]' }
        $name = $rest[0]
        foreach ($o in $rest | Select-Object -Skip 1) {
            if ("$name`:$o" -ne 'droidloom:--no-gapps') { Fail "unknown option for ${name}: $o" }
        }
        # addon.sh expects tools/add-NAME.sh (and tools/shell-fix/ for denial) next to it.
        $stage = Join-Path ([System.IO.Path]::GetTempPath()) ('o1s-' + [guid]::NewGuid().ToString('N'))
        $t = Join-Path $stage 'tools'
        New-Item -ItemType Directory -Force -Path (Join-Path $t 'shell-fix') | Out-Null
        try {
            Copy-Normalized (Join-Path $Tools "add-$name.sh") $t
            Copy-Normalized (Join-Path $Tools 'shell-fix\shell-select-payload.sh') (Join-Path $t 'shell-fix')
            Write-Host "== running add-$name.sh on the phone (it asks for the phone's PIN)"
            Invoke-Payload addon.sh -Sudo -Files @($t) -Arguments $rest; $rc = $LASTEXITCODE
            if ($rc -eq 0) { Write-Host '== done. Reboot the phone to use it: o1s.ps1 reboot' }
        } finally { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
    }
    'steam' {
        $fex = if ($env:STEAM_FEX) { $env:STEAM_FEX } else { '1' }
        Invoke-Payload steam.sh -Env @{ STEAM_FEX = $fex } `
            -Files @((Join-Path $Tools 'steam\phone-steam-setup.sh'), (Join-Path $Tools 'steam\gtk2')); $rc = $LASTEXITCODE
    }
    'mesa-x11' {
        Need-Key
        if ($rest.Count -and $rest[0] -eq 'rollback') {
            Invoke-Ssh -Tty -Command ('[ -d /opt/mesa-g78.prev ] || { echo no /opt/mesa-g78.prev; exit 1; }; ' +
                'sudo sh -c ''rm -rf /opt/mesa-g78 && mv /opt/mesa-g78.prev /opt/mesa-g78 && ldconfig'' && ' +
                'echo ''rolled back; log out of the shell or reboot to apply'''); $rc = $LASTEXITCODE
            break
        }
        $ver = '26.3.2'
        $tar = Build-File "artifacts\mesa\mesa-$ver.tar.xz"
        $sha = ((Get-Content (Join-Path $Tools 'add-mesa-g78.sh') | Where-Object { $_ -match '^SHA=' } | Select-Object -First 1) -replace '^SHA=', '') -replace '["'']', ''
        if ((Get-FileHash -Algorithm SHA256 -LiteralPath $tar).Hash.ToLower() -ne $sha.Trim().ToLower()) { Fail 'mesa tarball checksum mismatch' }
        Invoke-Ssh -Command 'mkdir -p ~/mesa-g78-x11' | Out-Null
        $stage = Join-Path ([System.IO.Path]::GetTempPath()) ('o1s-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $stage | Out-Null
        try {
            Copy-Normalized (Join-Path $Repo 'mesa\patch_mesa_g78.py') $stage
            Copy-Normalized (Join-Path $Tools 'phone\mesa-g78-x11.sh') $stage
            Rename-Item (Join-Path $stage 'mesa-g78-x11.sh') 'phone-part.sh'
            & scp -q @SshOpt $tar (Join-Path $stage 'patch_mesa_g78.py') (Join-Path $stage 'phone-part.sh') "${Phone}:mesa-g78-x11/"
            if ($LASTEXITCODE -ne 0) { Fail 'copying to the phone failed' }
            Invoke-Ssh -Tty -Command ('SHA=' + (Q $sha.Trim()) + ' VER=' + $ver + ' bash mesa-g78-x11/phone-part.sh'); $rc = $LASTEXITCODE
        } finally { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
    }
    'panvk' {
        $sub = if ($rest.Count) { $rest[0] } else { '' }
        $jobs = if ($env:JOBS) { $env:JOBS } else { '6' }
        if ($sub -in 'deps', 'follow', 'status', 'install', 'test', 'remove') {
            Invoke-Payload panvk.sh -Env @{ JOBS = $jobs } -Arguments @($sub); $rc = $LASTEXITCODE
        } elseif ($sub -eq 'build') {
            Need-Tool tar 'tar.exe ships with Windows 10 1803 and newer.'
            $src = if ($env:PANVK_SRC) { $env:PANVK_SRC } else { Join-Path (Split-Path -Parent (Get-BuildRoot)) 'sources\panvk-v9' }
            if (-not (Test-Path (Join-Path $src 'src\panfrost\vulkan\meson.build'))) { Fail "PanVK source not found at $src (set PANVK_SRC)" }
            if (-not (Select-String -Quiet -SimpleMatch "host_machine.system() == 'android'" -LiteralPath (Join-Path $src 'meson.build'))) {
                Fail "Linux build patch (Android-only -llog) missing in $src\meson.build"
            }
            if (-not (Select-String -Quiet -SimpleMatch 'panvk_jm_drm_queue_submit' -LiteralPath (Join-Path $src 'src\panfrost\vulkan\jm\panvk_vX_gpu_queue.c'))) {
                Fail "panfrost submit path missing: apply mesa/panvk-v9-linux.patch to $src"
            }
            Invoke-Payload panvk.sh -Arguments @('check'); if ($LASTEXITCODE -ne 0) { exit 1 }
            Write-Host '== pushing source'
            # Through cmd.exe: a PowerShell 5.1 pipeline would corrupt the binary stream.
            $remote = 'rm -rf /tmp/panvk-v9 && mkdir -p /tmp/panvk-v9/src && tar -xzf - -C /tmp/panvk-v9/src'
            $sshLine = 'ssh -i "' + $Key + '" -o IdentitiesOnly=yes -o ConnectTimeout=10 ' + $Phone + ' "' + $remote + '"'
            & cmd.exe /c ('tar -C "' + $src + '" --exclude=.git -czf - . | ' + $sshLine)
            if ($LASTEXITCODE -ne 0) { Fail 'pushing the source failed' }
            Invoke-Payload panvk.sh -Env @{ JOBS = $jobs } -Arguments @('start'); if ($LASTEXITCODE -ne 0) { exit 1 }
            Write-Host '   Ctrl-C only stops watching; the build keeps running. Resume with: o1s.ps1 panvk follow'
            Invoke-Payload panvk.sh -Arguments @('follow'); $rc = $LASTEXITCODE
        } else { Fail 'usage: o1s.ps1 panvk deps|build|follow|status|install|test|remove' }
    }

    'vibrator' { Invoke-Payload test-vibrator.sh -Sudo; $rc = $LASTEXITCODE }
    'speakers' {
        $src = Get-Content -Raw -LiteralPath (Join-Path $Repo 'rootfs\rootfs.sh.in')
        $m = [regex]::Match($src, "t2s-audio-start <<'AS'\r?\n(.*?)\r?\nAS\r?\n", 'Singleline')
        if (-not $m.Success) { Fail 'could not extract t2s-audio-start' }
        $stage = Join-Path ([System.IO.Path]::GetTempPath()) ('o1s-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $stage | Out-Null
        try {
            $f = Join-Path $stage 't2s-audio-start'
            [System.IO.File]::WriteAllText($f, ($m.Groups[1].Value -replace "`r`n", "`n") + "`n")
            $a = @(); if ($rest.Count) { $a = @($rest[0]) }
            Invoke-Payload speakers.sh -Files @($f) -Arguments $a; $rc = $LASTEXITCODE
        } finally { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
    }
    'dvfs' {
        if ($rest.Count -lt 1 -or $rest[0] -notin 'on', 'smooth', 'enable', 'disable') { Fail 'usage: o1s.ps1 dvfs on|smooth|enable|disable' }
        Invoke-Payload dvfs.sh -Sudo -Arguments @($rest[0]); $rc = $LASTEXITCODE
    }
    'charger-status' { Invoke-Payload charger-status.sh; $rc = $LASTEXITCODE }
    'audio-debug' {
        Need-Key
        $prm = '/sys/module/snd_soc_exynos2100_abox2/parameters'
        Invoke-Ssh -Tty -Command ("sudo sh -c 'echo 24 > $prm/pos_log' && echo armed"); $rc = $LASTEXITCODE
        if ($rc -eq 0) {
            $out = Join-Path $env:USERPROFILE 'audio-debug.txt'
            $stage = Join-Path ([System.IO.Path]::GetTempPath()) ('o1s-' + [guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Force -Path $stage | Out-Null
            try {
                Copy-Normalized (Join-Path $Tools 'phone\audio-capture.sh') $stage
                & cmd.exe /c ('ssh -i "' + $Key + '" -o IdentitiesOnly=yes ' + $Phone + ' "bash -s" < "' +
                    (Join-Path $stage 'audio-capture.sh') + '" > "' + $out + '" 2>&1')
                Write-Host "saved $out"
            } finally { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }
    'cam-probe' {
        $apply = if ($rest.Count -and $rest[0] -eq 'apply') { '1' } else { '0' }
        Invoke-Payload cam-probe.sh -Sudo -Arguments @($apply) -Files @((Build-File 'tools\camera\o1s_cam_probe.ko')); $rc = $LASTEXITCODE
    }
    'pull-stock-tee' {
        Need-Tool adb 'Install Android platform-tools: winget install Google.PlatformTools'
        $out = Join-Path $Repo ('artifacts\fingerprint-stock\' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
        New-Item -ItemType Directory -Force -Path (Join-Path $out 'files') | Out-Null
        & adb wait-for-device; & adb root 2>&1 | Out-Null; Start-Sleep 2; & adb wait-for-device
        if (((& adb shell id -u) | Out-String).Trim() -ne '0') { Fail 'adb is not root (enable rooted debugging in Lineage)' }
        Write-Host "== state -> $out"
        function AdbTo([string]$c, [string]$file) { (& adb shell $c 2>&1 | Out-String) -replace "`r", '' | Set-Content -NoNewline -LiteralPath (Join-Path $out $file) }
        AdbTo 'getprop ro.build.fingerprint; uname -a' 'build.txt'
        AdbTo 'ls -la /dev/tz* /dev/tee* /dev/qbt* /dev/esfp* 2>&1' 'nodes.txt'
        AdbTo 'lsmod 2>/dev/null | grep -iE "tzdev|qbt|fingerprint"' 'modules.txt'
        AdbTo 'ps -A -o PID,USER,NAME,ARGS | grep -iE "tz|tee|biometric|fingerprint|bauth"' 'procs.txt'
        AdbTo 'dmesg 2>/dev/null | grep -iE "tzdev|teegris|tzlog|qbt|fingerprint"' 'dmesg.txt'
        AdbTo 'getprop | grep -iE "tee|tz|fingerprint|biometric"' 'props.txt'
        Write-Host '== live device tree: qbt2000 node, its pin groups and regulator'
        AdbTo 'for n in $(find /proc/device-tree -type d -name "qbt2000*" 2>/dev/null); do echo "### $n"; for f in $n/*; do [ -f "$f" ] && { printf "%s: " "${f##*/}"; od -An -tx1 -v "$f" | tr -s " \n" " "; echo; }; done; done' 'dt-qbt2000.txt'
        AdbTo 'grep -rl "VDD_BTP_1P8" /proc/device-tree 2>/dev/null | head -5' 'dt-btp-regulator.txt'
        Write-Host '== init scripts that start TEE or fingerprint services'
        AdbTo 'grep -lsiE "tzdaemon|tzts|teegris|/dev/tz|biometrics|fingerprint" /vendor/etc/init/*.rc /system/etc/init/*.rc /vendor/etc/init/hw/*.rc' 'rc-list.txt'
        Write-Host '== libraries and binaries those need'
        $list = @(Get-Content (Join-Path $out 'rc-list.txt'))
        $list += ((& adb shell 'ls /vendor/lib64/libteecl.so /vendor/lib64/libbauth*.so /vendor/lib64/libtzsl*.so /vendor/lib64/libtees*.so /vendor/bin/tz* /vendor/bin/hw/*biometrics* /vendor/bin/hw/*fingerprint* 2>/dev/null') -replace "`r", '')
        $list += ((& adb shell 'ls -d /vendor/tee /vendor/tee/driver 2>/dev/null') -replace "`r", '')
        $list = $list | Where-Object { $_.Trim() } | Sort-Object -Unique
        $list | Set-Content -LiteralPath (Join-Path $out 'pull-list.txt')
        foreach ($f in $list) {
            # Refuse anything outside /vendor and /system, whatever the lists say.
            if ($f -notmatch '^/(vendor|system)/') { Write-Host "skip (outside /vendor and /system): $f"; continue }
            $d = Join-Path (Join-Path $out 'files') ((Split-Path -Parent $f) -replace '/', '\')
            New-Item -ItemType Directory -Force -Path $d | Out-Null
            & adb pull $f "$d\" 2>&1 | Out-Null
            if ($LASTEXITCODE -ne 0) { Write-Host "could not pull $f" }
        }
        Write-Host '== done'
        (Get-ChildItem -Recurse -File (Join-Path $out 'files')).Count
        Get-Content (Join-Path $out 'procs.txt')
    }

    # ---- build commands: inside WSL ----
    'check-host' { Invoke-Build 'check-host.sh' $rest; $rc = $LASTEXITCODE }
    'build-kernel' { Invoke-Wsl ('cd ' + (Wsl-RepoArg) + ' && KERNEL_LLVM=${KERNEL_LLVM:-1} tools/build.sh' + (($rest | ForEach-Object { ' ' + (Q $_) }) -join '')); $rc = $LASTEXITCODE }
    'build-recovery' { Invoke-Build 'build-recovery.sh' $rest; $rc = $LASTEXITCODE }
    'build-rootfs' { Invoke-Build 'build-rootfs.sh' $rest; $rc = $LASTEXITCODE }
    'build-busybox' { Invoke-Build 'build-busybox.sh' $rest; $rc = $LASTEXITCODE }
    'add-denial' { Invoke-Build 'add-denial.sh' $rest; $rc = $LASTEXITCODE }
    'add-droidloom' { Invoke-Build 'add-droidloom.sh' $rest; $rc = $LASTEXITCODE }
    'add-mesa' { Invoke-Build 'add-mesa-g78.sh' $rest; $rc = $LASTEXITCODE }
    'grow-image' { Invoke-Build 'grow-image.sh' $rest; $rc = $LASTEXITCODE }
    'merge-native' {
        # merge-native [IMG [OVL]]: repo-relative paths inside WSL, e.g.
        # artifacts/full/rootfs-o1s.img (default: artifacts/rootfs-o1s.img)
        $envText = ''
        if ($rest.Count -ge 1) { $envText += 'IMG=' + (Q $rest[0]) + ' ' }
        if ($rest.Count -ge 2) { $envText += 'OVL=' + (Q $rest[1]) + ' ' }
        Write-Host "== in WSL: ${envText}tools/merge-native-image.sh"
        Invoke-Wsl ('cd ' + (Wsl-RepoArg) + ' && ' + $envText + 'tools/merge-native-image.sh')
        $rc = $LASTEXITCODE
    }
    'pack-odin' { Invoke-Build 'pack-odin.sh' $rest; $rc = $LASTEXITCODE }
    'test-qemu' { Invoke-Build 'test-qemu.sh' $rest; $rc = $LASTEXITCODE }
    'make-release' { Invoke-Build 'make-release-image.sh' $rest; $rc = $LASTEXITCODE }
    'check-release' { Invoke-Build 'check-release-image.sh' $rest; $rc = $LASTEXITCODE }
    'sync-modules' { Invoke-Build 'sync-overlay-modules.sh' $rest; $rc = $LASTEXITCODE }
    'apply-patches' { Invoke-Build 'apply-kernel-patches.sh' $rest; $rc = $LASTEXITCODE }
    'helper-apk' { Invoke-Wsl ('cd ' + (Wsl-RepoArg) + ' && cd helper-app && ./build-apk.sh' + (($rest | ForEach-Object { ' ' + (Q $_) }) -join '')); $rc = $LASTEXITCODE }
    'wsl' {
        if ($rest.Count -lt 1) { Fail 'usage: o1s.ps1 wsl SCRIPT [ARGS]   (a script under tools/)' }
        $s = $rest[0] -replace '\\', '/'
        if ($s -notmatch '^[A-Za-z0-9_./-]+\.sh$' -or $s -match '\.\.') { Fail "not a tools/ script name: $s" }
        $more = @(); if ($rest.Count -gt 1) { $more = $rest[1..($rest.Count - 1)] }
        Invoke-Build $s $more; $rc = $LASTEXITCODE
    }
    default { Write-Host "o1s: unknown command '$cmd'" -ForegroundColor Red; Show-Help; exit 1 }
}
exit $rc
