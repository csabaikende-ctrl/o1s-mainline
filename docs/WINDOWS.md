# Tethered boot from Windows (no WSL, no usbipd)

Building the kernel and the root image still happens in WSL ([`WSL.md`](WSL.md)).
Running the phone from a Windows PC does not need WSL anymore: the phone's
tethered kernel shows up as a normal USB network adapter that Windows drives
with its own driver, and a small Python program serves the root disk.

This replaces the usbipd route, where every disk read went phone → Windows →
usbipd → WSL, and a dropped USB link froze the phone.

> **Status: tested in a Windows virtual machine, not yet on a real PC with a
> real phone.** What was checked (2026-12-26, Windows Server 2025 VM with
> Windows PowerShell 5.1 and Python 3.12):
> - `o1s.ps1 tether` found a network card with the phone's MAC address, set
>   10.21.0.1, added the firewall rule and internet sharing, and served the
>   image. An emulated ARM system (standing in for the phone) booted to its
>   login prompt from that disk. Connections from any other address were
>   blocked. Ctrl-C stopped the server and removed the rule and the sharing.
> - `image-import`, `image-info` and `image-merge` worked on a full-size image.
> - Phone commands (`perf`, `charger-status`, `run`, `install-thermald`,
>   `install-reboot-android`, `vibrator`) ran against that emulated ARM system
>   over SSH, including sudo, files with Windows line endings and tricky
>   arguments.
>
> Not tested yet: a real phone on a real Windows 10/11 PC. That means the USB
> side (Windows loading its own NCM network driver and the serial port driver
> for the phone) and real hardware commands. The build commands through WSL
> were not run either. Please report how it goes.

## Easiest: `setup.ps1` does all of it

In PowerShell **as administrator**, from the repo (or from a downloaded copy of
`tools\windows\setup.ps1`):

```powershell
powershell -ExecutionPolicy Bypass -File tools\windows\setup.ps1
```

It turns on the Windows features for WSL (restart once when it says so, then run
it again), installs WSL from Microsoft (its signature is checked), the Arch Linux
WSL distribution, adb, the OpenSSH client, and Python (tethering from Windows) or
usbipd-win (tethering through WSL). Then it clones the repo inside WSL and runs
`tools/setup.sh` there, which asks the rest and builds everything. At the end it
copies the phone SSH key to Windows, copies the root image to `C:\o1s` for the
tethered boot, and prints the next steps. Running it again continues where it
stopped.

Tested in a Windows Server 2025 VM up to installing WSL and Arch; the build part
inside WSL could not be run there (the test VM was too small), so a first real
run may still hit problems. The manual steps below do the same by hand.

## What you need

- Windows 10 version 2004 or newer, or Windows 11
- [Python 3](https://www.python.org/downloads/windows/), for example
  `winget install Python.Python.3.12` (open a new PowerShell afterwards)
- [Brokkr](https://github.com/Gabriel2392/brokkr-flash) to flash the recovery slot
- a tethered recovery built **after** the NCM gadget change (commit `18ddbb3`,
  `O1S_GADGET=ncm`, the default). Older recovery images use a USB network type
  (CDC ECM) that Windows has no driver for; they only work with WSL + usbipd.
- the repo on the Windows side, for example
  `git clone https://github.com/csabaikende-ctrl/o1s-mainline C:\o1s\repo`
  (or *Code → Download ZIP* on GitHub and unpack it to `C:\o1s\repo`)

## 1. Build in WSL, as before

Follow [`WSL.md`](WSL.md) up to the built images, then (in WSL):

```bash
KERNEL_LLVM=1 tools/build.sh
```
```bash
tools/build-recovery.sh
```

## 2. Copy the root image to Windows

The disk server reads a plain image file. Copy it out of WSL without the empty
space (it is a sparse 10–32 GB file with much less real data). In PowerShell
(no administrator needed):

```powershell
mkdir C:\o1s
py C:\o1s\repo\tools\o1s-nbd-server.py import \\wsl$\archlinux\root\o1s-mainline\artifacts\rootfs-o1s.img C:\o1s\rootfs-o1s.img
```

If the phone already booted tethered from WSL and you want to keep what changed
on it (installed apps, settings, the SSH key), merge that overlay first, in WSL:

```bash
qemu-img convert -p -O raw artifacts/tether-overlay.qcow2 artifacts/rootfs-merged.img
```

and import `rootfs-merged.img` instead.

## 3. Flash the recovery

With the phone in download mode, Brokkr's **AP** slot gets
`\\wsl$\archlinux\root\o1s-mainline\artifacts\odin\o1s-recovery-tethered.tar.md5`.
BL, CP and CSC stay empty.

## 4. Boot the phone

1. If usbipd still holds the phone from earlier tests, release it (PowerShell
   as administrator): `usbipd unbind --all`. The new gadget has a different USB
   ID (`1d6b:0104`), so an old binding normally does not catch it anyway.
2. Start the tether script in an **administrator** PowerShell:

   ```powershell
   powershell -ExecutionPolicy Bypass -File C:\o1s\repo\tools\windows\o1s-tether.ps1 -Image C:\o1s\rootfs-o1s.img
   ```

3. Boot the phone with **Volume Up + Power**, USB cable plugged in.

The script waits for the phone's adapter (recognised by its fixed MAC address
`02-21-00-00-00-01`), gives it `10.21.0.1`, allows only the phone through
Windows Firewall to the disk port, shares the PC's internet with the phone
when Windows allows it (WinNAT), and serves the image. Once the phone is up:

```powershell
ssh user@10.21.0.2
```

Shut the phone down before pressing Ctrl-C in the script window. Ctrl-C removes
the firewall rule and the internet sharing again.

## Where the phone's changes go

The image itself is never written. Everything the phone changes goes into two
files next to it, `rootfs-o1s.img.ovl.idx` and `rootfs-o1s.img.ovl.dat`.

- **see how much changed:** `py C:\o1s\repo\tools\o1s-nbd-server.py info C:\o1s\rootfs-o1s.img`
- **start over:** delete the two `.ovl.*` files (phone off, script stopped)
- **keep the changes for good:** `py C:\o1s\repo\tools\o1s-nbd-server.py merge C:\o1s\rootfs-o1s.img`
  writes them into the image and deletes the overlay

## Native install: SSH from Windows

With Linux installed on the phone (`USER-GUIDE.md`, "Native install") there is
no disk to serve, so `o1s-tether.ps1` isn't needed. The phone still brings up
the same USB network adapter and is always `10.21.0.2`; give the PC its address
by hand. Not tested on a real PC yet.

1. Boot the phone into Linux with the USB cable plugged in. In *Device Manager*
   → *Network adapters* a *UsbNcm Host Device* appears.
2. In PowerShell **as administrator**, find that adapter by its fixed MAC
   address and give it `10.21.0.1`:

   ```powershell
   $a = Get-NetAdapter | Where-Object MacAddress -eq '02-21-00-00-00-01'
   New-NetIPAddress -InterfaceIndex $a.ifIndex -IPAddress 10.21.0.1 -PrefixLength 24
   ```

3. Log in (normal PowerShell is fine):

   ```powershell
   ssh -i $env:USERPROFILE\.ssh\o1s_phone user@10.21.0.2
   ```

4. Finish the setup (SSH key, sensor hub, thermal, Wi-Fi, Bluetooth; asks the
   phone's PIN for sudo):

   ```powershell
   powershell -ExecutionPolicy Bypass -File C:\o1s\repo\tools\windows\o1s.ps1 finish
   ```

To remove the address again (as administrator):
`Remove-NetIPAddress -IPAddress 10.21.0.1 -Confirm:$false`. Once Wi-Fi works,
SSH over Wi-Fi or Tailscale works too, without the cable.

## All commands from PowerShell: `o1s.ps1`

`tools\windows\o1s.ps1` is the Windows entry point for every o1s command. Run
it without arguments for the full list. If PowerShell refuses to run scripts,
start each command with `powershell -ExecutionPolicy Bypass -File` in front.

```powershell
cd C:\o1s\repo
.\tools\windows\o1s.ps1
```

- **Phone commands** (vibrator test, installers, add-ons, Steam, Mesa, PanVK,
  screen recording and so on) run natively. They use Windows' own `ssh`/`scp`
  and the same phone-side scripts (`tools\phone\`) as the Linux tools.
- **Tethered boot** is `o1s.ps1 tether C:\o1s\rootfs-o1s.img` (administrator
  PowerShell), the same as `o1s-tether.ps1` above.
- **Build commands** (`build-kernel`, `build-rootfs`, `build-recovery`,
  `add-denial` and so on) run inside WSL2, started from PowerShell. The kernel
  and the Arch root filesystem can't be built on Windows itself: the kernel's
  build system, the ARM chroot and the ext4 image all need Linux. Set
  `O1S_WSL_REPO` if the repo in WSL is not `~/o1s-mainline`.

The SSH key, once (asks the phone user's PIN):

```powershell
.\tools\windows\o1s.ps1 setup-key
```

After the first Linux boot, `finish` does the key plus the sensor hub, thermal
throttling, Wi-Fi/Bluetooth rebind fix and Bluetooth address installers in one
go:

```powershell
.\tools\windows\o1s.ps1 finish
```

Then for example:

```powershell
.\tools\windows\o1s.ps1 vibrator
.\tools\windows\o1s.ps1 addon denial
.\tools\windows\o1s.ps1 reboot
```

## Serial console

The phone also shows up as a COM port (USB serial, `usbser`). Any serial
terminal (PuTTY, Windows Terminal with a serial profile) at 115200 baud gives a
login prompt, which helps when the network side does not come up.

## If it doesn't work

- **The script keeps waiting for the phone:** open Device Manager. Under
  *Network adapters* there should be a *UsbNcm Host Device*. If the phone shows
  up as an unknown device instead, the recovery is probably an older build
  (CDC ECM), or Windows 10 is older than version 2004.
- **"internet for the phone: off":** WinNAT is not available on this Windows
  installation. The phone boots and works over USB; only its own internet
  access is missing.
- **The phone freezes:** look at the script window. A dropped USB link shows up
  there as the phone disconnecting. Try another port (directly on the PC, no
  hub) and cable, and set *USB selective suspend* to *Disabled* in the power
  options. Lines starting with `!!` mean reading or writing the image file on
  the PC failed, and they say why.
- **`!! read ... failed: No space left on device`:** the drive holding the
  image is full, or Windows thinks it is. Free some space. In testing, this
  happened once right after `image-merge`: Windows reported the drive as full
  although the space was there, and a restart of Windows fixed it. If it
  happens after a merge, restart Windows before booting the phone.
