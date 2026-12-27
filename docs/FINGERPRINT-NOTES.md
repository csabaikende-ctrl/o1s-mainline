# Fingerprint on the S21 (o1s): notes

> 🇧🇷 [Português](pt-BR/FINGERPRINT-NOTES.md)

Status: research only, most likely blocked (see below). The qbt2000 and tzdev
modules build (`tools/fingerprint/build-fp-modules.sh`) and the sensor's DT
node is in behind `O1S_FINGERPRINT=1`; nothing is installed or loaded.
These notes compare the S21 with the r8q (Galaxy S20 FE) fingerprint plan in omamobile/omamobile (`device/r8q/FINGERPRINT-PLAN.md`).

## Known blocker (read first)

The t2s project (Galaxy S21+, same Exynos 2100 and TEEGRIS) already went
further than this port: see `docs/UPSTREAM.md` section 3.14.

- tzdev loads, the EL3 handshake completes, `/dev/tzdev` appears, and TAs
  that live inside EL3 can be opened and called.
- File-based TAs (FINGER, GATEKEEPER and the driver TAs) always fail with
  `TEEC_ERROR_SECURITY` at the EL3 ACSD check (`verify_ta_image`). Every way
  of uploading the genuine `startup.tzar` panicked EL3 userboot.
- The qbt2000 driver probes and switches LDO24, but SPI2/USI2 is guarded by
  the TZASC: writing its `SW_CONF` hung the bus in every clock setting. No
  finger events ever arrived.

The check is in EL3 firmware, which is the same on the S21, so expect the same
result here. The tzdev and qbt2000 ports below stay as research only. Never
write the USI2 `SW_CONF` register from Linux.

## The S21's hardware and stock stack

- Sensor: Qualcomm 3D Sonic (ultrasonic), `compatible = "qcom,qbt2000"` in the
  stock device tree (`o1s_eur_openx_w01_r16.dts`, node `qbt2000`), with
  `qcom,ipc-gpio` and `qcom,wuhb-gpio` (wake-up/finger-detect) lines.
- Stock kernel driver: `drivers/fingerprint/qbt2000_common.c` / `qbt2000_spidev.c`.
  Like the r8q's Goodix driver, it only handles power, reset, the finger-detect
  interrupts and clocks; the image data goes through the secure world.
- Secure world: Samsung TEEGRIS (Exynos), reached through Samsung's `tzdev`
  driver (`drivers/misc/tzdev`, `/dev/tzdev`). Not Qualcomm QSEE.

## What the S21's files show (from proprietary_vendor_samsung_o1s)

- `vendor/lib64/libbauthserver.so` exports the same plain C API as on the
  r8q: `ss_fingerprint_open`, `_close`, `_pre_enroll`, `_enroll`,
  `_post_enroll`, `_authenticate`, `_enumerate`, `_remove`, `_cancel`,
  `_request`, `_get_auth_id`, `_set_active_group`.
- It needs `libbauthtzcommon.so`, `libteecl.so` (Samsung's TEEGRIS client),
  `libbinder`, `libutils`, `libcutils`, `liblog`, `libcrypto` and the four
  sensor-test libraries (egis, goodix, qfp, synaptics). All are in the vendor
  repo or the ROM's system image.
- `libbauthtzcommon.so` talks to the trusted app through standard GlobalPlatform
  calls (`TEEC_InitializeContext`, `TEEC_OpenSession`, `TEEC_InvokeCommand`,
  shared memory) plus Samsung's `TEECS_SetCluster`/`TEECS_OpenSession`.
- The fingerprint trusted app is `vendor/tee/00000000-0000-0000-0000-46494e474502`
  ("FINGE" in hex); TEEGRIS driver apps are in `vendor/tee/driver/`.

## TEEGRIS kernel side (`tzdev`, stock Lineage kernel)

- Size: 40 C files, about 285 KB (`drivers/misc/tzdev`). Self-contained:
  SMC calls into the secure world, a character device, shared memory and
  "inter-world" sockets. Built as a module on stock (`CONFIG_TZDEV=m`).
- Stock options: `TEEGRIS_VERSION=4`, `TZDEV_SK_MULTICORE`, `TZLOG`,
  `TZ_BOOT_LOG`, `TZIRS`, `TZDEV_IWI_EVENT=900`, `TZDEV_IWI_PANIC=901`,
  `TZDEV_SWD_PANIC_IS_CRITICAL=y`, `ION_FD2PHYS=y`.
- Mainline problems: ION is gone upstream. `ION_FD2PHYS` is an optional piece
  (dma-buf to physical address); check whether the fingerprint path needs it
  before porting it to dma-heaps.
- Device tree: one node, from `exynos2100.dts`:
  `teegris { compatible = "samsung,teegris"; interrupts = <0 0x364 4>, <0 0x365 4>; };`
  (SPI 868 = event, SPI 869 = secure-world panic). Our DTS already reserves the
  TEEGRIS log memory (`log_teegris@f4b00000`).
- Safety: with `TZDEV_SWD_PANIC_IS_CRITICAL`, a secure-world panic takes the
  whole phone down. The kernel driver itself never touches efs or RPMB;
  secure storage goes through user-space daemons, which on stock write to efs
  and persist. Those must be pointed at copies on userdata before any test.
- Sensor drivers on stock: `SENSORS_QBT2000=m` and `SENSORS_FINGERPRINT_LSI=y`.

## What carries over from the r8q plan

- No native libfprint driver: capture, matching and template keys live in a
  signed trusted app; the protocol is not public. Same conclusion here.
- The bridge idea: Samsung's `libbauthserver.so` exports plain C entry points
  (`ss_fingerprint_open`, `_enroll`, `_authenticate`, `_enumerate`, `_remove`,
  `_cancel`). A small bionic program can call them directly and talk to fprintd,
  skipping servicemanager, Gatekeeper and Keymaster. We already run a stock
  bionic daemon this way for the sensor hub (`tools/sensorhub`: `linker64` +
  `LD_PRELOAD` shim), so the same pattern fits.
- Keep secure-storage requests on userdata copies; never let them reach efs.

## What does not carry over

- Their kernel work is QSEECOM (`/dev/qseecom` on `qcom_scm`). The S21 needs
  `tzdev` for TEEGRIS instead, plus the TEEGRIS user-space pieces (trusted app
  loader and storage daemons) from the vendor partition. Porting `tzdev` to 7.4
  is the biggest unknown.
- No optical-sensor work: no panel HBM spot or white mask for an ultrasonic
  sensor. Touch "finger on sensor" events may still matter.

## First steps (when picked up)

1. Done: files and exports listed above. Next (needs the phone, read-only
   adb pull of /vendor): `libteecl.so`, the TEEGRIS daemons and their init
   .rc files, to see which ioctls and storage paths they use. They are not in
   proprietary_vendor_samsung_o1s.
2. Check what `tzdev` needs from the kernel (SMC interface, memory regions) and
   whether the trusted app loads without Android's init.
3. Only then port `qbt2000` power/IRQ handling and write the bridge.

## Progress (2026-12-24)

- `linux/drivers/fingerprint/`: stock `qbt2000` driver plus Samsung's
  `fingerprint_sysfs` class, updated for 7.4 (class_create, timer and GPIO API
  changes, void remove). Builds as two modules, out of the kernel config:
  `make ARCH=arm64 LLVM=1 M=drivers/fingerprint modules`. Not installed or
  loaded anywhere; the image scripts do not pick these modules up.
  The driver only does power, pins and the finger-detect / IPC interrupts;
  the sensor data goes through TEEGRIS.
- `tools/fingerprint/pull-stock-tee.sh`: read-only copy of `libteecl.so`,
  the TEE/biometrics daemons and their init scripts from stock Lineage, plus
  the live `qbt2000` device tree node (real GPIO banks and the `VDD_BTP_1P8`
  supply; the stock DTS only has unresolved phandles). No debugfs, no efs,
  no block devices.
- Done (2026-12-27): the `qbt2000` DTS node, from the live node (see "In the
  repo" below). Still missing before a first test: the user-space TEE client.
  The `tzdev` port and the TEEGRIS node are done (below).

## tzdev (TEEGRIS kernel driver) port, 2026-12-24

`linux/drivers/misc/tzdev/` holds Samsung's tzdev, copied from the stock Lineage
kernel and built out of tree:

    make ARCH=arm64 LLVM=1 M=drivers/misc/tzdev modules

The `Kbuild` file there fixes the options to the stock exynos2100/o1s values
(TEEGRIS 4, IWI event/panic 900/901, SK multicore, TZLOG with 8 pages, TZIRS,
boot log, secure-world panic is critical). ION_FD2PHYS is left out because ION
no longer exists upstream. tzdev is not in drivers/misc/Makefile or Kconfig, and
no image script installs it.

Changes for 7.4:
- `crypto/sha.h` -> `crypto/sha2.h`; `class_create()` takes one argument.
- `get_user_pages_remote()` new signature; `KSTAT_QUERY_FLAGS` -> `AT_STATX_SYNC_AS_STAT`.
- `get/put_online_cpus()` -> `cpus_read_lock/unlock()`.
- `struct timespec` + `getnstimeofday()` -> `timespec64` + `ktime_get_real_ts64()`.
- `vma->vm_flags` writes -> `vm_flags_set()/vm_flags_clear()`.
- freezer_count()/freezer_do_not_count() removed upstream: the wait uses
  `TASK_UNINTERRUPTIBLE | TASK_FREEZABLE` instead.
- Android GKI VFS namespace import dropped (not upstream).
- Unexported symbols replaced: `irq_to_desc()` -> `irq_get_irq_data()`,
  `sched_setscheduler()` -> `sched_set_fifo()` (mid RT priority instead of the
  maximum), `get_mm_exe_file()` -> local helper that takes `mm->exe_file`
  under the mmap read lock.

Result: tzdev.ko builds (83 KB) with only missing-prototype and two old
upstream warnings. It has NOT been loaded on hardware.

Before loading it on the phone:
- Done: the DTS has the `samsung,teegris` node with interrupts SPI 868 and 869
  (`<0 0x364 4>, <0 0x365 4>`).
- With SWD_PANIC_IS_CRITICAL a secure-world panic panics the kernel, so the
  first load should be on a tethered boot where a reboot is harmless.
- Done (2026-12-27): the user-space side is pulled, see below.

## In the repo (2026-12-27)

The 2026-12-24 work above lived only in a local `linux/` tree. What the repo
now carries:

- `kernel/drivers/fingerprint/qbt2000-o1s.c`: one module, ported from
  Samsung's `qbt2000_common.c` to current APIs (GPIO descriptors, devm,
  `sysfs_emit`, const class). Same `/dev/qbt2000_fd`, `/dev/qbt2000_ipc`,
  ioctl numbers and `/sys/class/fingerprint/fingerprint` attributes as stock,
  so the stock HAL could use it. Changes from stock:
  - no spidev node: on retail phones the secure world owns the SPI bus.
  - no SPI pin states: stock retail builds skip them too.
  - SPI clocks optional, because this port has no driver for the
    0x1a330000 clock controller.
  - no CPU boost and no debug timer.
  Builds with 0 warnings at W=1.
- `kernel/drivers/tzdev/tzdev-o1s-7.4.patch`: the tzdev port above as a
  patch (253 lines, 12 files) over Samsung's source. Applied to a clean
  checkout, it reproduces the 2026-12-24 tree exactly.
- `tools/fingerprint/build-fp-modules.sh`: builds `qbt2000-o1s.ko` and
  `tzdev.ko` against `linux/` into `artifacts/fp-modules/`. It needs a
  Samsung kernel source for tzdev (`SAMSUNG_KERNEL=...`). Compile only.
- `O1S_FINGERPRINT=1 tools/build.sh` adds the sensor node to the DTB: IPC
  gpa1-3, WUHB gpa1-1, chip QBT2608, model G99X, the stock position string,
  and S2MPS23 LDO24 (`VDD_BTP_1P8`, control register 0x5c) as its supply.
  LDO24 support was added to `t2s_s2mps23_ldo25.c`. Without the switch the
  DTB is byte-identical to before.

Checked on the PC only: the modules build and the DTB variants compile.
Nothing has been loaded on the phone. If it ever is, note the t2s result:
LDO24 and the probe worked there, but the trusted app could not be loaded.

## Stock pull, 2026-12-27 (Miku-Picked UI on the phone, adb root, read-only)

Saved in `artifacts/fingerprint-stock/<time>/` (Samsung files, not in git).
`tools/fingerprint/pull-stock-tee.sh` stopped early on the first run (a
missing glob failed the list under `pipefail`, and the DT search looked at
`/proc/device-tree`, which toybox `find` does not walk); both are fixed.

- Pulled: `tzdaemon`, `tzts_daemon`, `libteecl.so`, `libbauthserver.so`,
  `libbauthtzcommon.so`, the Samsung fingerprint HAL
  (`android.hardware.biometrics.fingerprint-service.samsung`), its init
  scripts, and the trusted apps in `/vendor/tee` (36 files, plus 5 in
  `/vendor/tee/driver`). The fingerprint TA is
  `00000000-0000-0000-0000-46494e474502` ("FINGE\x02").
- Device nodes on stock: `/dev/tzdev`, `/dev/tzirs`, `/dev/tziwshmem`,
  `/dev/tziwsock`, `/dev/qbt2000_fd`, `/dev/qbt2000_ipc`. Modules: `tzdev`,
  `qbt2000_spidev`, `fingerprint`, `fingerprint_sysfs`.
- Start order (teegris_v4.rc): on post-fs start `tzdaemon`, wait for
  `vendor.tzdaemon=Ready`, set `vendor.TEEGRIS.loaded`, start `tzts_daemon`,
  wait for `vendor.tzts_daemon=Ready`. Both run as user system.
- Live DT node `/samsung_mobile_device/qbt2000` (phandles resolved):
  - chip id `QBT2608`, model info `G99X`
  - `qcom,ipc-gpio` = gpa1-3 and `qcom,wuhb-gpio` = gpa1-1 (pinctrl@14EC0000,
    function 0xf = interrupt; wuhb has pull-down)
  - SPI pins gpp2-0..3 on pinctrl@10430000 (function 2 when on; off: CS
    output high, the rest input with pull-down); the SPI is driven by the
    secure world, not Linux
  - clocks `gate_spi_clk` (0x6df) and `ipclk_spi` (0x6f1) on the
    clock-controller at 0x1A330000
  - supply `VDD_BTP_1P8` = S2MPS23 LDO24

## How the S10+ mainline port does it (checked 2026-12-27)

[Redminote11tech/exynos9820-mainline-android](https://github.com/Redminote11tech/exynos9820-mainline-android)
(Galaxy S10+, Exynos 9820, Linux 7.2 under the stock Android 16) claims full
enrollment and unlock with the same QBT2000 sensor. Not verified here: this
comes from their README and source.

- Kernel driver: Samsung's qbt2000 with GPIO descriptors, like ours. Same
  lines (IPC gpa1-3, WUHB gpa1-1). The secure world drives SPI; Linux only
  keeps the SPI clocks on, through the mainline `clk-exynos9820` USI00
  clocks. It never writes the USI `SW_CONF` register.
- Touchscreen bridge: the `s6sy761` driver calls `qbt2000_fod_event()` when
  a touch lands on the sensor area, which feeds finger down/up into
  `/dev/qbt2000_fd`.
- TEEGRIS: in-tree tzdev with `CONFIG_TZDEV_DEPLOY_TZAR`. The kernel embeds
  Samsung's `startup.tzar` (about 5 MB, committed to their repo) and uploads
  it to the secure-world startup loader at boot. That is what the stock S10
  kernel does too.
- User space: the stock Android vendor partition (tzdaemon, fingerprint HAL,
  trusted apps from `/vendor/tee`) runs unchanged on top.

Why it probably does not carry over to the S21:
- The S21 stock kernel does not deploy `startup.tzar` (`TZDEV_DEPLOY_TZAR`
  is off in `exynos2100.config` and `o1s.config`; it is TEEGRIS 4). On the
  S21 the bootloader side handles it, and t2s found that uploading it from
  Linux panics EL3 userboot.
- t2s's blocker is the EL3 check on file-based trusted apps, which the S10
  port never hits because its firmware takes the stock path.

What is worth taking:
- Keep the sensor's SPI clocks on. That needs a driver for the S21's
  0x1a330000 clock controller (gate 0x6df, IP clock 0x6f1), which this port
  lacks. Never write `SW_CONF`.
- A touchscreen bridge into `qbt2000-o1s` (our touch driver would call it).
- Run the stock vendor TEE stack unchanged instead of a rewritten client.
  On this port that would mean tzdaemon and the fingerprint HAL inside the
  Droidloom Android container, with `/dev/tzdev` and `/dev/qbt2000_*`
  passed in. Untested idea; the EL3 check may still refuse.
- Never commit `startup.tzar` or other Samsung TEE blobs here.
