<h1 align="center">o1s-mainline</h1>

<p align="center">
  Mainline Linux <b>7.4</b> for the Samsung Galaxy S21 (SM-G991B, Exynos 2100, codename <code>o1s</code>): Arch Linux ARM with the Denial Mobile shell, next to Android.
</p>

<p align="center">
  <a href="README.md">English</a> | <a href="README.pt-BR.md">Português</a>
</p>

<p align="center">
  <img src="docs/screenshots/helper-03-home-ready.png" width="220" alt="S21 Linux Helper app">
  &nbsp;
  <img src="docs/screenshots/linux-01-phoc-starting-qemu.png" width="220" alt="Linux booting">
</p>

> **Experimental.** Only ever write the **recovery** partition (and, for the
> native install, files inside Android's `/data`). Never write `sboot`, `pit`,
> `modem`, `efs`, `sec_efs` or `cpefs`. Flash with
> [Brokkr](https://github.com/Gabriel2392/brokkr-flash), **AP slot only**.

## About

Linux lives in the phone's **recovery** slot. Android stays on `boot`,
untouched. A normal power-on starts Android, and **Volume Up + Power** starts
Linux. The root filesystem comes either from the PC over USB (**tethered**,
nothing on the phone changes) or from an image file in Android's `/data`
(**native**, no PC needed).

This repository holds the kernel patches, the device tree, the root image
build, the tools and the **S21 Linux Helper** Android app that installs and
boots Linux from the phone. It builds on
[Leandro-74/o1s-mainline](https://github.com/Leandro-74/o1s-mainline), which
was derived from [t2s-mainline-linux](https://github.com/jimmycarles9991-glitch/t2s-mainline-linux)
(Galaxy S21+).

## What works

| Works | Notes |
| --- | --- |
| Display (120 Hz), touch, GPU (Mali-G78, OpenGL ES 3.1) | Panfrost with a G78-patched Mesa |
| Vulkan (experimental) | PanVK for Bifrost v9, per app: `panvk-run <app>` |
| Wi-Fi, Bluetooth | Per-phone Bluetooth address from the serial number |
| Speakers | |
| Auto-rotate, auto-brightness, proximity | Samsung sensor hub (SSP/BBD) driver and the stock `lhd` runtime |
| Battery, charging, thermal throttling | |
| Denial Mobile shell, Phosh as fallback | |
| Android apps and Google Play | Droidloom |
| Steam (native ARM64 client) | Big Picture works |
| Remote desktop | wayvnc: only in the Phosh session, it does not start under Denial (no virtual-pointer support) |
| Reboot to Android / download mode | reboot-mode DT node |
| Vibrator | MAX77705 haptic over the Exynos PWM, see [`docs/VIBRATOR.md`](docs/VIBRATOR.md) |

**Written but not yet tested on the phone:**
- fingerprint: qbt2000 and TEEGRIS `tzdev` drivers build, but nothing is installed. The t2s project found it blocked by EL3 firmware on the same chip, so it is unlikely to work; see [`docs/FINGERPRINT-NOTES.md`](docs/FINGERPRINT-NOTES.md)

**Not yet:** microphone, cameras, modem (calls, SMS, mobile data).

## Quick start (tethered, no changes to Android)

1. Flash `artifacts/odin/o1s-recovery-tethered.tar.md5` with Brokkr, AP slot only.
2. On the PC, keep this running:
   ```bash
   sudo tools/tether-root.sh
   ```
3. Power the phone off, then hold **Volume Up + Power**.

The full guide covers the native install, the helper app, getting back to stock
and sharing an image: [`docs/USER-GUIDE.md`](docs/USER-GUIDE.md).

**On Windows:** flashing works with Brokkr's Windows build, and the native
install needs no PC afterwards. Building needs Linux, which works in WSL2 (see
[`docs/WSL.md`](docs/WSL.md), tested by selekt.wrx). A native Windows route
for tethered boot and every phone command, without WSL or usbipd, has been
tested in a Windows virtual machine but **not yet on a real PC with a real
phone**: see [`docs/WINDOWS.md`](docs/WINDOWS.md).

## One-command setup

`tools/setup.sh` does the whole build on Linux or in WSL: it checks the PC and
fixes what it can (packages, pacman keys, ARM64 emulation, systemd in WSL), asks
everything up front (Linux or WSL, your PIN, tethered or native, storage size,
where your stock `boot.img` and `recovery.img` are, add-ons), copies what it
needs from your own phone with adb, builds the kernel, recovery and root image,
and tells you what to flash. It can be stopped and started again.

```bash
git clone https://github.com/csabaikende-ctrl/o1s-mainline.git
cd o1s-mainline
tools/setup.sh
```

On Windows, run `tools\windows\setup.ps1` in PowerShell as administrator: it
installs WSL2, Arch Linux, adb, the OpenSSH client and Python or usbipd-win, then
runs `setup.sh` inside WSL (see [`docs/WINDOWS.md`](docs/WINDOWS.md)). After the
phone's first Linux boot, `tools/setup.sh finish` (or `o1s.ps1 finish`) installs
the sensor hub, thermal throttling, the Wi-Fi/Bluetooth rebind fix and the
Bluetooth address service.

> **Status:** new and only partly tested. The questions, the image checks and
> the signed Arch Linux ARM download were tested; `setup.ps1` was tested in a
> Windows Server 2025 VM up to installing WSL and Arch. A full run from a clean
> PC to a booted phone has not been done yet. The manual steps below still work.

## Building

```bash
git clone https://github.com/csabaikende-ctrl/o1s-mainline.git
cd o1s-mainline
# --depth 1: only v7.4, not the whole history (much smaller download)
git clone --depth 1 --branch v7.4 https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git linux
tools/apply-kernel-patches.sh
```

Then:

```bash
tools/build-busybox.sh                                      # static ARM64 busybox (once)
KERNEL_LLVM=1 STOCK=/path/to/your/boot.img tools/build.sh   # kernel, modules, DTB
BASE=/path/to/your/recovery.img tools/build-recovery.sh     # tethered recovery image + Odin tar
BASE=/path/to/your/recovery.img O1S_ROOT=data tools/build-recovery.sh   # native recovery image
sudo O1S_USER=user O1S_PIN=<your-pin> tools/build-rootfs.sh # Arch Linux ARM root image
```

- `STOCK` and `BASE` are backups of your own phone's `boot` and `recovery`
  partitions (default paths: `reference/boot-lineage.img`,
  `reference/recovery-lineage.img`).
- `O1S_PIN` is the numeric login password and lock-screen PIN baked into the
  root image (there is no default). Pick your own; for an image to share, use
  `tools/make-release-image.sh`, which removes it again.
- `tools/check-host.sh` checks that the PC has everything first.
- `sudo tools/build-full-image.sh` builds a root image with Denial, Droidloom and the G78
  Mesa included, in `artifacts/full/` (the Mesa step takes several hours).
- Firmware (Wi-Fi, Bluetooth, touch, audio DSP, sensor hub) must come from your
  own device or ROM. None is shipped: see [`firmware/README.md`](firmware/README.md).
- The kernel patches are explained in
  [`kernel/patches/o1s-7.4-tree/README.md`](kernel/patches/o1s-7.4-tree/README.md).

## S21 Linux Helper and the ROM

The helper app (`helper-app/`) installs Linux into `/data/o1s-linux`, lets you
choose its size, flashes or restores the recovery kernel, and quick-boots into
Linux. It works three ways:
- through a ROM-side service (Miku-Picked UI with the helper built in)
- with root
- or it tells you it can do neither

The ROM changes are on `picked-16` branches of the o1s and universal2100-common
device trees: see [`docs/ROM.md`](docs/ROM.md). A native install needs a ROM
built with `EXYNOS2100_METADATA_ENCRYPTION=false`.

## Project structure

```text
o1s-mainline/
├── bootloader/   # boot stub and Android boot image packer
├── docs/         # user guide, status, hardware notes, screenshots, demo video
├── firmware/     # how to extract firmware from your own device (no blobs)
├── helper-app/   # S21 Linux Helper app and its root-side service
├── kernel/       # config fragments, drivers, o1s DTS, patches for Linux 7.4
├── mesa/         # Panfrost Mali-G78 patch script
├── rootfs/       # initramfs and root image files
└── tools/        # build, flash, tether, install and test scripts
```

## Documentation

- [`docs/USER-GUIDE.md`](docs/USER-GUIDE.md): booting, tethered and native
  install, everyday use, back to stock
- [`docs/WSL.md`](docs/WSL.md): building from Windows in WSL2
- [`docs/WINDOWS.md`](docs/WINDOWS.md): tethered boot straight from Windows
- [`docs/STATUS.md`](docs/STATUS.md): per-subsystem bring-up status
- [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md): boot flow, kernel and DTS layout
- [`docs/PITFALLS.md`](docs/PITFALLS.md): bring-up pitfalls and their fixes
- [`docs/INDEX.md`](docs/INDEX.md): everything else

Em português: [README.pt-BR.md](README.pt-BR.md).

## Credits

- [Leandro-74/o1s-mainline](https://github.com/Leandro-74/o1s-mainline) and
  [t2s-mainline-linux](https://github.com/jimmycarles9991-glitch/t2s-mainline-linux):
  the port this builds on
- Samsung's open-source kernel (via the LineageOS / Miku-Picked UI Exynos 2100
  trees): sensor hub, fingerprint and TEEGRIS drivers
- [exy2100](https://github.com/exy2100) and Macktherealonereally: Exynos 2100
  device trees and sources
- [Denial Mobile](https://github.com/denialwm/denial), Droidloom, Mesa
  (Panfrost/PanVK) and [Brokkr](https://github.com/Gabriel2392/brokkr-flash)
- selekt.wrx: testing on a real S21, including the first build on Windows (WSL)
  and the first tethered boot from it, which turned up many of the fixes above,
  and the first confirmation that the vibrator fix works

## License

GPL-2.0. See [LICENSE](LICENSE).
