# Architecture

> 🇧🇷 [Português](pt-BR/ARCHITECTURE.md)

## Boot Flow
1. Samsung S-Boot initializes DRAM, the EL3/EL2 firmware and the `s6e3fab` AMOLED panel (`1080x2400`, framebuffer at `0xfa000000`).
2. A normal power-on loads `BOOT` and starts Android. **Volume Up + Power** loads `RECOVERY`, which holds this port.
3. The recovery image (made by `tools/build-recovery.sh` from the phone's own recovery image) contains `bootloader/stub.bin`, the mainline `Image` and `exynos2100-o1s.dtb`. The stub unmasks the DECON hardware trigger and jumps to the kernel.
4. The embedded initramfs (`rootfs/init.c` + `rootfs/rootfs.sh.in`) brings up the USB composite gadget (`usb0` at `10.21.0.2/24` + `ttyGS0`), then picks the root from the DTB bootargs:
   - `o1s.root=nbd` (tethered): `nbd-client` connects to `10.21.0.1:10809`, where the PC's `tools/tether-root.sh` serves the root image with `qemu-nbd` (writes go to a qcow2 overlay on the PC). Android's userdata is never touched.
   - `o1s.root=data` (native): loop-mounts `/data/o1s-linux/rootfs.img` from Android's f2fs userdata. The image is installed by the S21 Linux Helper app. This needs a ROM build without metadata encryption (`docs/ROM.md`).
   - Fallback: a `tmpfs` root streamed from the PC over TCP port `2324`.
5. systemd starts the Denial Mobile shell (Phosh as fallback) on the phone screen. SSH and Tailscale are available for remote access; wayvnc only works in the Phosh session.
6. Going back: a normal reboot (or the Reboot to Android app, via the `reboot-mode` DT node) starts Android again.

## Repository Layout
- `bootloader/` — AArch64 boot stub (`stub.S`, `stub.c`, `stub.ld`) and Android boot image packer (`pack.py`).
- `kernel/dts/exynos2100-o1s.dts` — Device tree for the Galaxy S21 (`SM-G991B`, `o1s`).
- `kernel/patches/o1s-7.4-tree/` — The port as patches on Linux `v7.4` (see its README). The older numbered patches in `kernel/patches/` are from the 7.3 port and are kept for reference.
- `kernel/drivers/` — Out-of-tree Exynos 2100 drivers (UFS, ACPM PMIC/regulators, USB2 PHY, backlight, MAX77705 MUIC, S2MPB02 torch, DisplayPort out, ABOX audio, cpufreq, clocks).
- `kernel/config/` — Kernel config fragments merged by `tools/build.sh`.
- `rootfs/` — Minimal PID 1 (`init.c`), the root selection script (`rootfs.sh.in`), and on-phone services (`o1s-thermald`, `o1s-bt-address`, `o1s-wireless-rebind`).
- `helper-app/` — S21 Linux Helper (Android app, root helper script, ROM integration files).
- `mesa/` — Mali-G78 patch for Mesa's Panfrost driver.
- `tools/` — Build, flash-prep, tether, install and test scripts.
- `firmware/` — List of the device firmware the image needs (no blobs committed).
- `docs/` — Documentation, starting at `docs/INDEX.md`.

## Key Hardware Facts (`o1s`)
- Display DDIC is `s6e3fab` (`s6e3fab_unbound1_a3_s0`, `1080x2400`, 60/120 Hz).
- Touchscreen (`slsi,slsi_ts` at `hsi2c_8` `0x48`, `y792_o1.bin`) is powered by S2MPS23 LDO27 (`1.8V`) and S2MPS24 LDO21 (`3.0V`).
- GPU: Mali-G78 MC14 (Panfrost; Mesa needs the G78 model patch).
- Wi-Fi/BT: `BCM4375B1` (brcmfmac PCIe and hci_bcm UART).
- Sensors sit behind the Broadcom sensor hub (SSP/BBD over SPI), with Samsung's `lhd` runtime.
- Haptics: MAX77705 haptic driven by the Exynos PWM timer (channel 0), not a Cirrus CS40L25A.
- Battery: `4000 mAh`, MAX77705 charger and MAX17xxx fuel gauge.
- Storage: UFS 3.1 (`sda13` boot, 64 MiB recovery partition, `sda34` userdata).
