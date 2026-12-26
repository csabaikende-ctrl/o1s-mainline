# Tethered boot from Windows (no WSL, no usbipd)

Building the kernel and the root image still happens in WSL ([`WSL.md`](WSL.md)).
Running the phone from a Windows PC does not need WSL anymore: the phone's
tethered kernel shows up as a normal USB network adapter that Windows drives
with its own driver, and a small Python program serves the root disk.

This replaces the usbipd route, where every disk read went phone → Windows →
usbipd → WSL, and a dropped USB link froze the phone.

> **Status:** tested so far in virtual machines on Linux: the USB gadget against
> a virtual USB controller, and the disk server by booting the full ARM system
> from it in QEMU. The PowerShell script has not run on Windows yet, and the
> first run on a real S21 + Windows PC is still to come. Please report how it goes.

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

## SSH key and phone scripts

Windows has an SSH client built in. Make a key once and copy it to the phone
(it asks for the phone user's PIN):

```powershell
ssh-keygen -t ed25519 -f $env:USERPROFILE\.ssh\o1s_phone -N '""'
type $env:USERPROFILE\.ssh\o1s_phone.pub | ssh user@10.21.0.2 "mkdir -p ~/.ssh && cat >> ~/.ssh/authorized_keys"
```

The `tools/*.sh` phone scripts (vibrator test, add-ons on the phone and so on)
are bash scripts: run them from Git Bash (`winget install Git.Git`), from the
repo folder.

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
  options.
