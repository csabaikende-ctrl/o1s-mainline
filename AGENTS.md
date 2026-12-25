# AGENTS.md

Project-specific instructions for `o1s-mainline`.

## Stack
- Linux kernel `v7.4` mainline (ARM64, `aarch64`), built with LLVM. Port changes live in `kernel/patches/o1s-7.4-tree/` (applied with `git am --keep-cr`, then `git apply` for the working-tree patch).
- Exynos 2100 device tree `kernel/dts/exynos2100-o1s.dts` (this copy is the one the build uses), out-of-tree drivers in `kernel/drivers/`, config fragments in `kernel/config/`.
- AArch64 boot stub (`bootloader/stub.S`, `bootloader/stub.c`, `bootloader/pack.py`), packed into the phone's RECOVERY image by `tools/build-recovery.sh`.
- Initramfs (`rootfs/init.c`, `rootfs/rootfs.sh.in`) with two root modes: `o1s.root=nbd` (tethered, root served by the PC) and `o1s.root=data` (native, `/data/o1s-linux/rootfs.img`).
- Root image: Arch Linux ARM with the Denial Mobile shell (Phosh as fallback), G78-patched Mesa, Droidloom for Android apps (`tools/build-rootfs.sh`).
- Android helper app (`helper-app/`, "S21 Linux Helper") and its ROM integration (`docs/ROM.md`).

## Target Systems
- **Build host:** Arch Linux (`x86_64`) with `clang`, `lld`, `aarch64-linux-gnu-gcc`, `dtc`, `python3`, `qemu-img`, `qemu-user-static` (binfmt), `arch-install-scripts`, `adb`. Windows users: WSL2, see [`docs/WSL.md`](docs/WSL.md).
- **Flashing:** Brokkr (official releases from `Gabriel2392/brokkr-flash` only), AP slot only.
- **Target device:** Samsung Galaxy S21 (`SM-G991B`, codename `o1s`, Exynos 2100).

## Issue Tracking
- Repository: `csabaikende-ctrl/o1s-mainline` (forked from `Leandro-74/o1s-mainline`).

## Build and Verification Commands (Arch Linux Host)
- Kernel `Image`, modules and DTB: `KERNEL_LLVM=1 STOCK=<boot.img> tools/build.sh`
- Tethered recovery image: `tools/build-recovery.sh`; native: `O1S_ROOT=data tools/build-recovery.sh`
- Root image: `sudo tools/build-rootfs.sh`
- Syntax-check shell scripts: `bash -n tools/<script>.sh`
- Syntax-check Python scripts: `python3 -m py_compile bootloader/pack.py`
- Boot the root image in QEMU without the phone: `tools/test-qemu.sh`

## Documentation
- Start at [`docs/INDEX.md`](docs/INDEX.md).

## Project-Specific Safety Rules
- Only ever flash the `RECOVERY` partition (tethered or native image), or `BOOT`, and `USERDATA` only when the user chooses a native install. Never write `sboot`, `pit`, `modem`, `efs`, `sec_efs` or `cpefs`.
- Brokkr: AP slot only, BL/CP/CSC empty.
- Never commit proprietary firmware blobs (`*.bin`, `*.hcd`, `*.blob`, `nvram*.txt`, `bcmdhd_*`), partition images (`*.img`), device dumps (`reference/`), or the helper app signing key (`helper-app/keys/`).
- No default passwords in images; the user sets their own PIN.
- On stock Android, never read debugfs and never touch `/sys/bbd/*` (CFI panic and reboot). Never unload `broadcom_sensorhub`.
- Never write the USI2 `SW_CONF` register (the fingerprint SPI bus is secure-guarded; it hangs the bus).
- Do not modify `rootfs-o1s.img` while `artifacts/tether-overlay.qcow2` exists.
- Keep the USB gadget network (`usb0`, `10.21.0.2/24`) and ACM serial console (`ttyGS0`) available as the recovery path.
