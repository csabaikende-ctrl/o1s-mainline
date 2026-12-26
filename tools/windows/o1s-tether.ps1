<#
.SYNOPSIS
  Tethered boot of the o1s phone straight from Windows: no WSL, no usbipd.

.DESCRIPTION
  The Windows counterpart of tools/tether-root.sh. The phone's tethered
  recovery kernel shows up as a USB network adapter (NCM, driven by Windows'
  own UsbNcm driver) plus a serial port. This script:
    1. waits for that adapter (it has the fixed MAC 02-21-00-00-00-01),
    2. gives it 10.21.0.1/24 (the phone is 10.21.0.2),
    3. allows the phone's disk connection through Windows Firewall,
    4. shares the PC's internet with the phone (WinNAT), if Windows allows it,
    5. serves the root image with tools/o1s-nbd-server.py until Ctrl-C.
  Steps 3 and 4 are undone when it stops. The phone's changes go to an
  overlay next to the image (IMAGE.ovl.idx / IMAGE.ovl.dat); the image itself
  is never written.

  Needs: Windows 10 2004 or newer, Python 3 (winget install Python.Python.3.12),
  an administrator PowerShell, and a phone kernel built with O1S_GADGET=ncm
  (the default since the NCM gadget change).

.PARAMETER Image
  The raw root image, e.g. C:\o1s\rootfs-o1s.img (see docs/WINDOWS.md for
  copying it out of WSL with o1s-nbd-server.py import).

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File o1s-tether.ps1 -Image C:\o1s\rootfs-o1s.img
#>
param(
    [Parameter(Mandatory = $true)][string]$Image,
    [int]$Port = 10809,
    [switch]$NoInternet
)
$ErrorActionPreference = 'Stop'

$HostIP = '10.21.0.1'
$PhoneIP = '10.21.0.2'
$HostMac = '02-21-00-00-00-01'
$RuleName = 'o1s tether (phone disk)'
$NatName = 'o1s-tether'

function Fail($msg) { Write-Host "o1s-tether: $msg" -ForegroundColor Red; exit 1 }

$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Fail 'run this in an administrator PowerShell (right-click > Run as administrator)'
}
if (-not (Test-Path -LiteralPath $Image -PathType Leaf)) { Fail "image not found: $Image" }
$Image = (Resolve-Path -LiteralPath $Image).Path

$Server = Join-Path (Split-Path -Parent $PSScriptRoot) 'o1s-nbd-server.py'
if (-not (Test-Path -LiteralPath $Server)) { Fail "missing $Server (keep this script in the repo's tools\windows folder)" }

# A real python.exe path, not the Microsoft Store alias, so the firewall rule
# can name the program.
$Python = $null
foreach ($c in @('py', 'python', 'python3')) {
    $cmd = Get-Command $c -ErrorAction SilentlyContinue
    if (-not $cmd) { continue }
    try {
        $args3 = @(); if ($c -eq 'py') { $args3 = @('-3') }
        $p = & $cmd.Source @args3 -c 'import sys; print(sys.executable)' 2>$null
        if ($LASTEXITCODE -eq 0 -and $p -and (Test-Path -LiteralPath $p.Trim())) { $Python = $p.Trim(); break }
    } catch { }
}
if (-not $Python) { Fail 'Python 3 not found: winget install Python.Python.3.12  (then open a new PowerShell)' }
Write-Host "== python: $Python"

Write-Host '== waiting for the phone (boot it with Volume Up + Power, USB cable plugged in)'
$adapter = $null
while (-not $adapter) {
    $adapter = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.MacAddress -eq $HostMac } | Select-Object -First 1
    if (-not $adapter) { Start-Sleep -Seconds 1 }
}
Write-Host "== phone network: $($adapter.Name) ($($adapter.InterfaceDescription))"
$ifIndex = $adapter.ifIndex

# Static address on the phone's adapter. It is stored with the adapter, so it
# comes back by itself if the USB link drops and returns.
Set-NetIPInterface -InterfaceIndex $ifIndex -AddressFamily IPv4 -Dhcp Disabled -InterfaceMetric 9000 -ErrorAction SilentlyContinue
$have = Get-NetIPAddress -InterfaceIndex $ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue
foreach ($a in $have) {
    if ($a.IPAddress -ne $HostIP) { Remove-NetIPAddress -InputObject $a -Confirm:$false -ErrorAction SilentlyContinue }
}
if (-not ($have | Where-Object { $_.IPAddress -eq $HostIP })) {
    New-NetIPAddress -InterfaceIndex $ifIndex -IPAddress $HostIP -PrefixLength 24 | Out-Null
}
Write-Host "== $($adapter.Name): $HostIP/24"

# Only the phone may reach the disk server, only on this port. Naming the
# program also keeps Windows from popping up its own firewall question.
Get-NetFirewallRule -DisplayName $RuleName -ErrorAction SilentlyContinue | Remove-NetFirewallRule
New-NetFirewallRule -DisplayName $RuleName -Direction Inbound -Action Allow -Protocol TCP `
    -LocalPort $Port -LocalAddress $HostIP -RemoteAddress $PhoneIP -Program $Python -Profile Any | Out-Null
Write-Host "== firewall: allowed $PhoneIP -> ${HostIP}:$Port"

$natMade = $false
if (-not $NoInternet) {
    try {
        Get-NetNat -Name $NatName -ErrorAction SilentlyContinue | Remove-NetNat -Confirm:$false
        New-NetNat -Name $NatName -InternalIPInterfaceAddressPrefix '10.21.0.0/24' | Out-Null
        $natMade = $true
        Write-Host '== internet for the phone: on (WinNAT)'
    } catch {
        Write-Host "== internet for the phone: off ($($_.Exception.Message.Trim()))" -ForegroundColor Yellow
        Write-Host '   The phone still boots; only its internet access is missing.' -ForegroundColor Yellow
    }
}

try {
    Write-Host "   phone SSH once booted: ssh user@$PhoneIP   (Ctrl-C here only after shutting the phone down)"
    # 0.0.0.0: the server keeps listening while the adapter is briefly gone;
    # the firewall rule above limits who can connect.
    & $Python $Server serve $Image --bind 0.0.0.0 --port $Port
} finally {
    Write-Host '== cleaning up'
    Get-NetFirewallRule -DisplayName $RuleName -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    if ($natMade) { Get-NetNat -Name $NatName -ErrorAction SilentlyContinue | Remove-NetNat -Confirm:$false }
}
