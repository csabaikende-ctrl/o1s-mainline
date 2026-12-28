# Changelog

[Português](CHANGELOG.pt-BR.md)

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). There are no
releases yet.

## [Unreleased]

### Added (Linux 7.4 port, 2026-12)
- Rebased the port on mainline Linux `v7.4`; the changes are kept as patches in `kernel/patches/o1s-7.4-tree/`.
- Recovery-slot boot: `tools/build-recovery.sh` packs the kernel into the phone's RECOVERY image (Volume Up + Power), so Android stays on `BOOT`. Two root modes: tethered (`o1s.root=nbd`, served by the PC with `tools/tether-root.sh` and a qcow2 overlay) and native (`o1s.root=data`, `/data/o1s-linux/rootfs.img` on userdata). Flashing uses Brokkr, AP slot only.
- S21 Linux Helper Android app (`helper-app/`): checks the ROM helper service or root, installs and resizes the native root image, flashes and restores recovery with checks and backups. Miku-Picked UI integration and a metadata-encryption build switch (`docs/ROM.md`).
- Root image with the Denial Mobile shell (Phosh as fallback), Droidloom with Google Play, Steam, wayvnc and Tailscale (`tools/build-rootfs.sh`, `tools/make-release-image.sh` with first-boot account setup).
- Display at 120 Hz; G78-patched Mesa 26.3.2 with X11 and Wayland; experimental PanVK Vulkan for Bifrost v9 (`panvk-run`).
- Speakers (both amps), with a fix for crackling playback.
- Samsung sensor hub (SSP/BBD) driver with the stock `lhd` runtime: auto-rotate, auto-brightness, proximity.
- Per-phone Bluetooth address from the serial number (`o1s-bt-address`), thermal throttling (`o1s-thermald`), charging limits, schedutil tuning.
- Reboot to Android and to download mode via a `reboot-mode` DT node, plus a Reboot to Android app.
- Vibrator: MAX77705 haptic over the Exynos PWM, with a duty limit and the PERIC0 PWM clock gate turned on at boot.
- Xbox Wireless Controller over Bluetooth: `tools/controller/install-hid-microsoft.sh` fixes its HID descriptor (buttons and rumble).
- `tools/setup.sh` and `tools/windows/setup.ps1`: one-command setup on Linux, WSL or Windows; native Windows tools for the tethered boot (`docs/WINDOWS.md`, not yet tested on a real PC).
- Fingerprint research: qbt2000 and TEEGRIS `tzdev` ported to 7.4 (build only, blocked by EL3 firmware).
- Emulator and QEMU test setups for the helper app and the native image; screenshots and a demo video in `docs/screenshots/`.
- Docs: user guide, WSL2 and Windows guides, vibrator, fingerprint and modem notes, Portuguese translations in `docs/pt-BR/`.

### Changed
- The DVFS pitfall is resolved: synchronous ACPM DVFS with `schedutil` and a 50 ms rate limit.
- The internal panel is used directly with the phone shell; the old headless GNOME setup below is from the 7.3 port.

### 7.3 port (2026-12, before the rebase)

#### Added
- Headless-by-default boot: internal panel blanked from the initramfs, `multi-user.target` default, and the `o1s-headless-display` watcher that starts GNOME (autologin, external display only via generated `/etc/xdg/monitors.xml`) when a USB-C DP monitor is attached.
- Documentation of all upstream `t2s-mainline-linux` implementations (`docs/UPSTREAM.md`): fork point, per-subsystem design and caveats, post-fork delta refreshed through upstream HEAD `9fa628b` (2026-12-17) including AP-direct audio, synchronous DVFS/`schedutil`, GPU devfreq, working NFC, and reverted camera work, binary payload provenance, and the phased `o1s` porting plan.
- Initial Samsung Galaxy S21 (`SM-G991B`, `o1s`) mainline Linux `7.3-rc5` port derived from `t2s-mainline-linux`.
- Device tree `kernel/dts/exynos2100-o1s.dts` adapted from live `SM-G991B` hardware dumps.
- Native Arch Linux host build script `tools/build.sh` and `rootfs/initramfs.list.in`.
- Native `ext4` `/dev/sda34` root support alongside `rootfs.img` and `tmpfs` USB push fallback in `rootfs/rootfs.sh.in`.
- Project documentation (`AGENTS.md`, `docs/INDEX.md`, `docs/ARCHITECTURE.md`, `docs/STATUS.md`) and bilingual README pair (`README.md`, `README.pt-BR.md`).
- S2MPS23 LDO27 (`tsp_io`, 1.8V) and S2MPS24 LDO21 (`tsp_avdd`, 3.0V) ACPM regulator support for `o1s` touchscreen power.

#### Fixed
- Fixed busybox `nc` EOF handling (`</dev/null`) and `usr/lib/os-release` symlink check in `rootfs/rootfs.sh.in`.
- Added stock Exynos 2100 DWC3 quirks (`snps,quirk-frame-length-adjustment = <0x20>`) to `kernel/dts/exynos2100-o1s.dts` for USB 2.0 hub stability.
