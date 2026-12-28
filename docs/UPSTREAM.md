# Upstream t2s implementations

> **Note (2026-12-25):** this catalogue was written for the 7.3 port. Since then
> the port moved to Linux 7.4 with the recovery-slot boot. It adapted the audio
> (AP-direct speakers), DVFS v4 with `schedutil`, GPU devfreq, the scanout list
> queue, the NXP NFC driver and the QCH clock fixes from this list, and added the sensor hub,
> PanVK and the vibrator on its own. The TEE/fingerprint findings in 3.14 still
> apply. For the current state see [`STATUS.md`](STATUS.md).

Analysis of [`t2s-mainline-linux`](https://github.com/jimmycarles9991-glitch/t2s-mainline-linux),
the Galaxy S21+ (`SM-G996B`, Exynos 2100) project this fork is derived from:
what each implementation is, how it is implemented, its caveats, and what can be
ported or improved on `o1s` (`SM-G991B`).

Snapshot: upstream `HEAD` is `9fa628b` (2026-12-17), 62 commits past release
tag `v126` (`d95910a`, 2026-12-14); no `v127` exists. This fork's last synced
upstream commit is still `5fe7ec5d` (2026-12-09, "DP-out live updates + panel
120Hz regression fixed"); our `kernel/patches/0100-t2s-intree.patch` is
byte-identical to that commit's blob. Sections 2 and 3 cover the delta through
`f473778` (2026-12-10 snapshot, 22 commits since the fork point); sections
3.11-3.15 cover `f473778..HEAD` (68 commits, refreshed 2026-12-17). Upstream
README/`PROJECT_STATUS.md` lag the code (they still describe ondemand/585 MHz
where HEAD ships schedutil/767 MHz) — trust the code over those docs.
Device-state claims about `o1s` were measured on the hardware on 2026-12-10
(kernel `7.3.0-rc5+ #3`, built 2026-12-09 19:53 -03, Arch Linux ARM, GNOME
51.2, Mesa 26.3.1).

Dispositions used below: **already here** (in our tree), **port** (apply as-is,
modulo `o1s` DTS differences), **adapt** (needs `o1s`-specific work), **skip**
(do not import), **experimental** (upstream itself has it parked).

Safety invariant, unchanged: only the `boot` partition is ever written. See
[`ARCHITECTURE.md`](ARCHITECTURE.md) and [`PITFALLS.md`](PITFALLS.md).

## 1. Fork point and delta overview

| Fact | Value |
| --- | --- |
| Upstream base pinned in `tools/build.sh` | mainline `e767a4ea70a3992c37ed604157d32f0dfbf9b1e3` (`7.3-rc5`) |
| Fork point | upstream `5fe7ec5d`, 2026-12-09 19:12 UTC (93rd of 115 commits) |
| Upstream HEAD analysed | `9fa628b`, 2026-12-17 (previous snapshot: `f473778`, 2026-12-10) |
| Delta since fork point | 90 commits, 172 files, +96,978/-54,212 lines (plus ~32 MB of binary payloads, section 4); since the previous snapshot: 68 commits, 160 files, +96,239/-54,162 |
| Identical files at HEAD | `bootloader/*`, most `kernel/config/*`, most `kernel/drivers/*`, patches `0001`-`0005`, `rootfs/init.c`, `tools/flash.sh` |
| Intentional `o1s` divergences | DTS (panel rails, battery, haptics), `tools/build.sh` asserts, `rootfs/rootfs.sh.in` native-ext4 boot, docs/README |

How the fork point was verified: file-blob comparison of every shared path
against upstream history. Our `0100` patch matches exactly one upstream blob —
that of `5fe7ec5d`. Two files match older upstream states: `t2s-dvfs.fragment`
and the cpufreq driver (both at `f267dc03`, 2026-12-07), which is consistent
with the fork having taken the cpufreq retry as-is before the v2 rework.

### 1.1 Post-fork commit inventory (2026-12-10 snapshot, 22 commits)

| Commit | Date (UTC) | Subject | Subsystem | Disposition |
| --- | --- | --- | --- | --- |
| `8fd8cdf` | 2026-12-09 19:16 | DP_OUT: document live-flip lag + primary-toggle hang | docs | already here (info) |
| `01dda64` | 2026-12-09 19:27 | README: DP-out screenshot | docs | skip |
| `cbd9a19` | 2026-12-09 19:29 | README: DP-out replug finickiness caveat | docs | already here (info) |
| `0337929` | 2026-12-09 19:30 | README: DP recovery may need full Linux reboot | docs | already here (info) |
| `e7fe155` | 2026-12-10 08:09 | scanout: 64-bit DMA mask (swiotlb-full on imported buffers) | display | **port** |
| `28a5b25` | 2026-12-10 08:12 | README: DP compositing is GPU (kmsro), not software | docs | info |
| `21df15f` | 2026-12-10 08:14 | rootfs: install mesa-g78 payload + session env (GPU accel) | GPU/userspace | **skip** (see 3.4) |
| `4f44422` | 2026-12-10 08:38 | Perf: GPU 600MHz fixed clock + ZRAM swap (2GiB, swappiness 100) | perf | **port** |
| `0bec207` | 2026-12-10 08:40 | rootfs: enable Panfrost profiling for GPU stats in System Monitor | GPU monitoring | **port** |
| `f957b13` | 2026-12-10 08:40 | rootfs: fix gpu-profile ExecStart escaping ($f literal) | rootfs bugfix | **port** (with 0bec207) |
| `596f9e3` | 2026-12-10 08:58 | tools: nvtop binary (Mali-G78 GPU monitor) + pushroot install | monitoring | adapt (build from patch) |
| `d048173` | 2026-12-10 09:10 | Kernel: cpufreq display module v2 + Panfrost fdinfo freq + ZRAM LZ4 | cpufreq/GPU | **adapt** (see 3.7) |
| `cfce759` | 2026-12-10 09:10 | nvtop: Mali-G78 MC14 name, g3d temp, engine-count util fix; zram lz4 | monitoring | adapt |
| `2852edb` | 2026-12-10 09:29 | cpufreq: pin display at true boot OPPs (-EINVAL target) + MODULE_UNLOAD | cpufreq | adapt |
| `a52a340` | 2026-12-10 09:29 | nvtop v2: engine-time utilization; cpufreq module persistence | monitoring/cpufreq | adapt |
| `cdbc9e3` | 2026-12-10 09:44 | cpufreq: fix freq table units (MHz numbers were passed as kHz) | cpufreq bugfix | adapt |
| `bf31a0b` | 2026-12-10 11:30 | Sensorhub attempt (parked): lhd runs, download stalls at ~8%; PL330 DMA; userspace governor | sensorhub | **experimental, skip for now** |
| `522fe41` | 2026-12-10 11:46 | Panel flip queue fix (black strobe) + live CPU DVFS via ondemand | display/cpufreq | **port** (flip) / adapt (DVFS) |
| `65ad35f` | 2026-12-10 12:10 | cpufreq unit: fixed freqs (userspace governor), fix $c expansion bug | cpufreq service | adapt |
| `0667b6c` | 2026-12-10 12:22 | README: v125 status refresh (DVFS boost, flicker fix, GPU bundle, sensorhub parked, DP unplug caveat) | docs | info |
| `f166eeb` | 2026-12-10 12:46 | NFC: clk_req-following CLKOUT1 gate in s2mpu (stock behavior, PLL still unlocked) | NFC | experimental |
| `f473778` | 2026-12-10 13:00 | NFC: session-gated pvdd + FW_CFG clk_type=0 (PLL still unlocked, parked) | NFC | experimental |

### 1.2 Post-snapshot inventory (`f473778..HEAD`, grouped; detail in 3.11-3.15)

| Thread (commits) | Subsystem | Disposition |
| --- | --- | --- |
| Audio: `f20209e`, `f7504ef`, `fd36938`, `379fdad`, `d95910a`, `8138ade` | ABOX bypass/runner abandoned; AP-direct `RDMA8->SIFS1` speakers working, mic parked | **adapt** staged, issue #11; bypass/injection **skip** |
| Perf: `c7e0a9d`, `4a777c0`, `932ac4e`, `aa248a3`, `8c799a8`, `1286885`, `83eb4c7`, `698b337`, `acefa6c`, `83da70c` | DVFS v4 synchronous, schedutil restored, GPU ACPM devfreq pin 767 MHz, scanout list queue, PSCI cpuidle | **adapt**, issues #5/#6 revised; cpuidle optional hunks only |
| NFC: `2fb28ef`, `47c63c9`, `4e1fe93`, `6264e5c`, `6cdd9c1`, `7cd1527` | PN547 tag detection working end-to-end + Python userspace | **adapt**, issue #12 |
| TEE/fingerprint: `53b142f`..`bde9138`, `7e25877`..`106e722` | tzdev handshake works; fingerprint parked at EL3 ACSD gate / TZASC-guarded SPI2 | **experimental / skip**; proprietary payloads never vendored |
| Camera: `83da70c`, `98d7389`, `4230b4a`, `392a24b`, `544bb44`, `bc23031`, `38b45ed`, `72130b4`, `7a30788`, `a7fabf6`, `dd1f69c` | CMGP/USI experiments hang boot, then fully reverted to v113 baseline | **skip** (absent at HEAD) |
| Poweroff/charger: `4969499`, `20aa4e8`, `e82adef` | Stay-off poweroff hardware-verified; charger-boot analysis docs-only; charge-menu reverted | **port** poweroff, issue #10; rest skip |
| Safety docs: `ae9e0d6`, `d4dc272` | `PARTITIONS.md` NEVER-TOUCH map (t2s LUN numbering) | **adapt rules only**, never copy the map |
| Modem: `abd2c8a`, `6c3e6d1`, `ba5dbc1`, `e52c46d`, `7a0c9f4`, `9fa628b` | CP boot flow documented M0-M2; SMC reachable; no driver in repo | **experimental, docs-only** |
| Tree sync/hygiene: `f20209e`, `c619f31` | DP pitch fix, MUIC PDO fast-charge, PL330 wrapper, `0100 -text` CRLF fix | **port** `.gitattributes` (#10); DP pitch deferred to #8; MUIC PDO generic candidate |

Release state: upstream tag `v126` ("both speakers + DVFS", 2026-12-14) is
the last release; HEAD is 62 commits past it with no `v127` tag. The `v125`
notes above (bootlinux.img, Heimdall/`dd` to `boot` only) still describe the
flashing paths supported here.

## 2. Inherited baseline (already in `o1s`)

These implementations arrived via patches `0001`-`0005`, `0100-t2s-intree.patch`
(327 files in our copy), out-of-tree drivers under `kernel/drivers/`, and the
config fragments. They are upstream's work; `o1s` adaptations are called out.

### 2.1 Boot stub and image packer

- **What:** an AArch64 freestanding stub (`bootloader/stub.S`/`stub.c`) packed
  into a stock Android boot image so S-Boot loads it, it unmasks the DECON
  hardware trigger (TRIG_CON bit 4), and jumps to the mainline kernel at
  `kernel_addr + 2 MiB` with the custom DTB appended right after the kernel.
- **How:** `bootloader/pack.py` parses boot header v0-v4, slots the stub
  padded to 2 MiB before the payload, recomputes the v0-v2 SHA1 `id`, and
  fixes AVB footer offsets when section sizes move. Mainline mode sets stub
  flags `32|4|16` (keep DECON unmasked) and a 3000 ms delay from `build.sh`.
  Guards refuse a stock image that already contains the stub, a DTB over
  2 MiB, a non-arm64 kernel magic, and ramdisk overlap on v0-v2.
- **Caveats:** probe-derived invariants (LK hands over DTB in x0, MMU off,
  CNTFRQ_EL0 unusable so the DTS forces 26 MHz) live only in DTS comments.
  `tools/build.sh` re-checks the outcome by grepping the DTB/Image for
  `samsung,o1s`, `y792_o1.bin`, the backlight compatible, the DWC3 quirk, and
  the CPU-park patch string.
- **Improvements:** assert the other load-bearing DTS properties the same way
  (GPU clock node, ZRAM-enabled config) once those land; extract and diff the
  flashed DTB in verification (on `o1s` the boot partition already contains
  the DWC3 quirk string, but the live DTB has not been extracted yet to
  confirm which build produced it).

### 2.2 Build system

- **What:** `tools/build.sh` takes the pinned mainline tree, applies
  `kernel/patches/*.patch` idempotently, copies custom drivers in, merges
  `tinyconfig` + ~25 fragments, builds `Image` + modules + DTB, packs the
  boot image.
- **How (upstream):** Docker by default, `ENGINE=host` alternative; clones
  current stable into `linux/` if missing (drift risk against the pinned
  base, documented upstream); a long existence check over ~50 required files.
- **Caveats:** driver-copy precedence — files copied from `kernel/drivers/`
  *after* patch application silently override the same file inside `0100`.
  This matters for cpufreq (section 3.7). Our build keeps the same order.
- **Improvements:** fail the build if a copied driver differs from the patch
  version; add `make modules_install` + `depmod` so modules land in
  `/lib/modules/<release>` instead of being hand-copied `.ko` files.

### 2.3 Device tree (`t2s` v113 → `o1s`)

Upstream carries three DTS generations (`v111`, `v112`, `v113`); `v113` is
current. The tree is annotated `[LIVE]`/`[PROBE]`/`[GUESS]` from live dumps
and stub probes — that annotation discipline is itself worth keeping.

`o1s` adaptations already made (do not re-import from upstream):

- Touch rails: `o1s` has no S2DOS05 sub-PMIC; touch I/O/AVDD come from
  S2MPS23 LDO27 (1.8 V) and S2MPS24 LDO21 (3.0 V) via ACPM speedy channels,
  instead of upstream's S2DOS05 LDO2/LDO3 on `hsi2c1`.
- Battery design capacity 4000 mAh (`SM-G991B`) vs 4800 mAh (`SM-G996B`).
- Haptics: MAX77705 vibrator on `o1s`, Cirrus CS40L25A on `t2s` (upstream
  packs `cs40l25a` firmware into the initramfs; not applicable here).
- DWC3 stock quirks (frame-length adjustment `0x20` etc., issue #3) exist
  only in our DTS — verified absent from upstream HEAD. Keep ours.
- Panel DDIC is `s6e3fab_unbound1_a3_s0` on `o1s` vs unbound2 on `t2s`;
  the brightness LUT in the shared backlight driver is the `t2s` one and
  works on `o1s`, but per-panel gamma rows are still LK's init values.

### 2.4 Display scanout and panel

- **What:** `drivers/gpu/drm/exynos2100/exynos2100_scanout.c` (in `0100`):
  a scanout-only DRM driver driving DECON0 window 2 ← DPP DMA1 over the
  bootloader-lit DSIM. It never touches panel clocks/power/video mode.
- **Modes:** advertises `1080x2400@60` (preferred) and `@120` (2× clock);
  on modeset it queues the vendor DCS rate sequence (F0 unlock, `0x60` =
  0x20/0x00, F7, F0 lock) through a third DT reg (DSIM window). Both scanout
  and backlight drivers plain-`ioremap()` the shared DSIM window (v97 fix for
  the `-EBUSY` that silently disabled refresh switching).
- **Brightness:** `t2s_s6e3fab_bl.c` writes DCS `0x51` as an 11-bit
  big-endian DBV through a 256-entry vendor LUT (v95 saga: 1-byte writes,
  little-endian packing, and >11-bit linear maps were all tried and measured
  wrong). Sysfs `s6e3fab-bl`, 0..255; floor is dim-but-visible, never black.
- **Blank/suspend (v123):** disable runs the full vendor sleep sequence
  (DISPOFF + SLPIN) and zeroes the bootloader framebuffer so no stale content
  flashes white/green; enable replays the display-on sequence (DSC PRA/PPS,
  SLPOUT, B9, BCTRL, TE, ESD, FFC, fps, DISPON). A v98-era bug queued a bogus
  48 Hz config at shutdown — fixed by never touching a sleeping panel.
- **Abandoned:** 48 Hz mode (v98) faded the panel to white→green→black and
  only reboot recovered it; DECON porch timing is LK-programmed per rate and
  nobody has modelled it. Do not re-add.
- **`o1s` status:** panel `connected`/`enabled` at `1080x2400`, backlight
  live. The flip-event bug fixed upstream after our fork point (3.1) is
  present in our driver verbatim, and we have neither the v1 nor the later
  v2 list queue (3.12) — port target for issue #5.

### 2.5 DisplayPort-out

- **What:** USB-C DP Alt Mode to an external monitor, the largest pre-fork
  upstream subsystem (`kernel/drivers/dp-out/t2s_dp_probe.c` grown into a
  full path inside `0100` + `docs/DP_OUT.md` upstream).
- **How:** PD contract + alt-mode entry via a MAX77705 MUIC/CCIC port; mux
  GPIOs driven like vendor (`aux-sw-oe` gpp13-3, `sbu-sw-sel` gpp12-0,
  `usb-con-sel` gpm17-0); combo PHY (gen2-v4) + HBR2 link training; DECON2/
  DPP2 scanout (DPP2 BASE = `fb_scanout` carveout physical address, AFBC off
  for raw framebuffers, XRGB8888) feeding DPIF2/SST1 at 1080p60; exposed as a
  DRM connector with a manual CRTC and a real vblank counter (hrtimer), so
  mutter modesets the live desktop onto the monitor and windows drag across
  displays. DisplayLink dongles work separately via DRM UDL over USB host.
- **Caveats (upstream, current):** link-training EQ can stick after replugs
  (recover by monitor power-cycle, orientation flip, full dock replug, or
  rebooting Linux); toggling "Primary Display" to DP-1 in Settings can hang
  the kernel — leave Built-in as primary; unplugging the dock can wedge a
  DP-1 commit (`flip_done timed out`) until reboot.
- **`o1s` status:** the DTS node, memory region and SysMMUs match upstream,
  but probe fails requesting the two SysMMU windows
  (`0x19d00000`/`0x19d10000`, error `-16`): something already claimed them.
  Untested with a monitor on `o1s`. **Improvement:** confirm who claims those
  regions on `o1s` (likely the scanout `memory-region` overlap) before
  testing DP-out.

### 2.6 GPU kernel support, Panfrost and Mesa

- **Kernel:** Panfrost in-tree patches in `0100` (`panfrost_features.h`,
  `_gem.c`, `_gpu.c`, `_issues.h`, `_job.c`) teach the driver the
  Exynos 2100 Mali-G78 (`GPU_PROD_ID 0x9202`). There is no `mali-supply`
  regulator, so Panfrost runs on a dummy regulator against the fixed-clock
  stub (400 MHz in our tree); no devfreq in our tree. Upstream has since
  added a real ACPM clock provider + OPP devfreq (stub unused) — see 3.12.
- **Mesa model patch:** `mesa/patch_mesa_g78.py` inserts
  `VALHALL_MODEL(PAN_PROD_ID(9,2,2), 0, "G78", "G77", ...)` before the unique
  G610 anchor in `pan_model.c` (developed against Mesa 26.2.4). Tilebuffer
  sizes/rates are copied from the G57 model and are explicitly unverified.
- **Why upstream needed a custom build:** at the time, stock Arch Mesa had
  no G78 model and fell back to llvmpipe. On `o1s` today the stock
  `mesa 26.3.1` already reports `Mali-G78 MC14 (Panfrost)`, GL 3.1 / GLES 3.1
  via `eglinfo`, and `gnome-shell` holds a Panfrost DRM client — the custom
  payload (3.4) is a downgrade here and must not be imported. (The device
  does carry two dangling `/usr/lib/dri/*_dri.so` symlinks to a nonexistent
  `libdril_dri.so`; harmless, owned by no package, tidy-up only.)

### 2.7 Storage (UFS)

- **What:** out-of-tree `kernel/drivers/ufs/ufs-e2100-drv.c` (copied into
  `drivers/ufs/host/` by the build; the older `*.stride128-good` and
  `*.final-candidate` alternates are in the git history) plus in-`0100` UFS core tweaks.
- **`o1s` status:** native root on `/dev/sda34` (ext4, 105 G). Boot-time
  `dme-set` UFS warnings appear benign. No post-fork upstream changes.

### 2.8 Touch, keys, haptics, torch, panel power

- **Touch:** vendor `sec_input`/`slsi_ts` stack in `0100`
  (`drivers/input/sec_input`), firmware `y792_o1.bin` on `o1s`. `o1s` boots
  it via the S2MPS23/S2MPS24 rails (2.3). Measured working (`event5`), with
  one wart: `sec_input_set_temperature: cannot find power supply` every
  ~30 s — the driver looks up a supply name this tree registers differently.
  **Improvement:** align the supply name (or rate-limit the log) in our
  patch copy.
- **Keys:** power is S2MPS23 PWRON behind ACPM (channel 2, STATUS1 `0x0e`
  bit 0, 50 ms poll, 2-sample debounce, `KEY_POWER`); volume is
  `gpio-keys-polled` (gpa0-3/4, stock debounce 15). Suspend-on-power-key is
  logind config (`HandlePowerKey=suspend`) that upstream created on-device —
  it is in neither tree's `rootfs.sh.in`. **Improvement:** script it.
- **Haptics:** upstream CS40L2X driver + firmware in initramfs; `o1s` uses
  the MAX77705 vibrator instead (2.3).
- **Torch:** `t2s_s2mpb02_torch.c`, new `hsi2c@14f00000` bus, LED at `0x59`,
  brightness 0-15 (= 0-300 mA/channel), buck enabled at probe.

### 2.9 Wi-Fi and Bluetooth

- **Wi-Fi:** Exynos PCIe host (in `0100`) + `brcmfmac` PCIe for BCM4375B1,
  firmware `brcmfmac43752-pcie(.samsung,o1s).bin` + `.clm_blob` + `.txt`
  from the device's stock firmware. `firmware_class.path=/usr/lib/firmware`
  is a bootarg, so the initramfs-stage probe fails `-2` benignly and the
  deferred retry in the real rootfs succeeds; missing `.txcap_blob` and the
  P2P/`WLC_SET_ROAM_TRIGGER -52` errors are also benign.
- **`o1s` adaptation (not upstream):** because the first probe still runs
  before the rootfs mounts, `o1s` ships an on-device
  `o1s-wireless-rebind.service` (unbind/bind `0000:01:00.0` and the BT UART
  after `local-fs.target`). It is not yet scripted into `rootfs/rootfs.sh.in`.
- **Bluetooth:** `hci_bcm` UART with the SEMCO patch file. The v124
  `HOST_WAKE_BT` wiring (gpa2-3 as EINT like stock) is in both trees and
  fixed periodic A2DP stutter upstream. Audio-out works glitch-free via
  PipeWire A2DP, bypassing ABOX entirely. On `o1s`, `hci0` exists and is
  patched, but is rfkill soft-blocked (persisted state) and powered off.

### 2.10 Battery, charging, thermal, RTC, power-off

- **Battery/charging:** mainline MAX77705 charger + `max17042` fuel gauge
  (`CONFIG_CHARGER_MAX77705=y`); AICL input adaptation; in `rootfs.sh.in` a
  udev rule raises input/charge limits to 2 A whenever the status becomes
  `Charging` (mainline defaults are 500/450 mA while PD negotiates up to
  15 V PPS — upstream observed 17 W PD). Stats expose capacity,
  `charge_full` vs design (= health %), cycle count, voltages/currents,
  temperature, and computed time-to-full/empty estimates (upstream commit
  `d3cd8274`, pre-fork).
- **Thermal:** ACPM TMU zones (big/mid/little/g3d/isp/npu/cp) registered as
  thermal zones from inside `t2s_acpm_rtc.c`, temps in °C×1000. Present and
  sane on `o1s` (39-48 °C idle).
- **RTC:** `t2s_acpm_rtc.c` reads/writes the S2MPS23 RTC over ACPM (7-counter
  bulk write + WUDR pulse, reg `0x02` bit 1). `RTC_SYSTOHC` is deliberately
  off. On `o1s` the RTC is ~3 h ahead of UTC with NTP unsynchronised —
  **improvement:** one `hwclock -w -u` after first NTP sync, then re-measure.
- **`o1s` warts:** fuel-gauge IRQ not found (`IRQ index 0 not found`, polling
  still works); MUIC mailbox `opcode 0x1c sync timeout`. Neither blocks the
  desktop; both are candidates for the same fix style as upstream's
  gauge work.

### 2.11 USB gadget, host, PHY

- **Gadget (recovery path):** USB composite `usb0` at `10.21.0.2/24` + ACM
  `ttyGS0`, kept unmanaged in NetworkManager so a broken rootfs/Wi-Fi can
  never lock the device out. `o1s` adds `10-unmanage-usb0.conf` on-device
  (not yet in `rootfs.sh.in`).
- **Host/OTG:** DWC3 `dr_mode = "otg"` + `usb-role-switch` (required for
  DRD registration on DWC3 ≥ 3.30a); role flipped via
  `/sys/class/usb_role/10e00000.usb-role-switch/role`; VBUS boost driven by
  the PHY driver through MAX77705 charger CNFG_00 (BOOST|OTG). DualSense
  controllers and phones enumerate as host devices upstream.
- **USB audio:** `CONFIG_SND_USB_AUDIO=y`. A hub + C-Media DAC enumerated
  and probed as audio/HID, then failed alt-setting selection (`cannot set
  freq`, reset loop) — likely a CM108 quirk, still open upstream. Direct
  dongle untested (none available to the author).
- **`o1s`-only fix:** the stock DWC3 quirks for HS-hub/FS-device split
  transactions (issue #3) are ours, absent upstream (2.3). The kernel
  currently flashed is build `#3` (2026-12-09 19:53); the fix commit is
  later (22:47). Rebuild + hub retest pending.
- **Known interaction (ours, in `PITFALLS.md`):** `serial-getty@ttyGS0`
  holding the ACM port blocks the device→host role switch inside
  `dwc3_gadget_exit`; stop it first.

### 2.12 Onboard audio (ABOX Calliope DSP) — parked upstream

The longest-running upstream saga; distilled from `docs/PROJECT_STATUS.md`
addenda v102-v119 and `docs/AUDIO_STATUS.md`. No post-fork changes — this is
inherited state, included because `o1s` inherits the driver verbatim.

- **What:** Samsung ABOX (Calliope DSP) audio stack ported into `0100`:
  `sound/soc/samsung/*`, `drivers/firmware/t2s_aboxfw{,2}.c`,
  `t2s_aboxprobe.c`, topology loader fixes, UAIF2 clock divider
  (`t2s_uaif2_clk.c`), ~50 DAI nodes in the DTS.
- **Fixed along the way:** a `dapm_connect_mux` panic on garbage enum texts
  (v102 guard with `strncpy_from_kernel_nofault`), tolerating one bad
  synthetic MUX route (v103), instantiating all stock ABOX DAI children
  (v104), and the root cause of the dangling enums — `dtexts[i]` pointed
  into the firmware blob freed after topology load; now `kstrdup` (v105,
  the function's own error path already `kfree`d each entry).
- **Still blocking:** the DSP takes an illegal instruction at DRAM
  `0x8005e3cc` (firmware padding) ~30 ms after "Calliope is ready to sing",
  regardless of graph state. EL2 S2MPU rejects every AUD `SET_S2MPU` open
  with `0x702` (PCIE works). Experiments that failed: AUD region opens
  (v111), PD save/restore cycles (v113/v114), hyp-untrap stub (v115),
  undef-resolver NOP-skip (v116 — DSP survived Go but IPC starved), secure
  ABOX-GIC SMC init (v117 — CPACR still traps), combined (v118 — froze the
  SoC). Resting builds upstream: v109 (stable, DSP faults) or v116 (alive
  but C2C-deadlocked, silent).
- **Workaround that works:** Bluetooth A2DP out (2.9) and USB audio (2.11).
- **Post-snapshot breakthrough (2026-12-14, see 3.11):** upstream abandoned
  the vendor DSP path for an AP-direct firmware-less route and got both
  onboard speakers working on `t2s`. The DSP-fault narrative above is now
  historical; the `o1s` port is issue #11.
- **`o1s` status:** `abox_tplg.bin` absent from the image → probe retries in
  a loop (511 kernel messages in one boot), `snd_soc_register_card` deadlocks
  between two kworkers (hung-task reports at 30 s/61 s), and PipeWire exposes
  only a dummy sink. **Improvement for us regardless of upstream:** ship the
  topology file or disable ABOX by default until it works — the current
  state spams logs and stalls boot workers.

### 2.13 Sensorhub baseline

- **What:** BCM47755 hub MCU (`ssp,BCM4773` on SPI7) powered by S2MPS23
  LDO25 (`vdd_mcu_1p8`); SSP core + BBD patch loader vendored in `0100`
  (`drivers/sensorhub/brcm/`); accel/gyro/light IIO channels exist.
- **Baseline limit:** the BBD application patch download was not implemented,
  so no samples flow. Section 3.8 is the post-fork attempt to close this; no
  further sensorhub progress landed after the 2026-12-10 snapshot (only the
  PL330 AXI-wrapper support inside the regenerated `0100`, `f20209e`).

### 2.14 NFC baseline

- **What:** NXP SN110U (DT `pn547@2b`, I2C at `0x2b` on `hsi2c@105b0000`)
  via mainline `nxp-nci`, with Samsung-specific additions in `0100`
  (`drivers/nfc/nxp-nci/core.c`): whole-frame RF board-config blocks written
  at DEV_UP (split per-parameter writes are rejected `-EPROTO`), proprietary
  extension activation (`NXP_ACT_PROP_EXTN`), CORE_INIT works. Supply is
  S2MPS23 LDO26 (`nfc_pvdd`); the external OSC clock is PMU_ALIVE CLKOUT1,
  force-enabled in the s2mpu initcall.
- **Baseline limit:** RF PLL never locks (NTF `0x121`), tag detection
  unconfirmed; needs a userspace stack (neard) for reads; eSE/card
  emulation not expected. Section 3.9 is the post-fork sequencing work.
  **Update (2026-12-15):** upstream fixed both the `-121` probe failure and
  the PLL lock, with tag reads verified — see section 3.13; port is issue #12.

### 2.15 Initramfs and rootfs provisioning (baseline)

- **Initramfs:** `rootfs/init.c` (PID 1, raw syscalls, framebuffer monitor
  pages) + `rootfs/rootfs.sh.in`. Upstream boot order: `/android/linux/rootfs.img`
  on f2fs `sda34`, else tmpfs tarball over TCP 2324. `o1s` inserts native
  ext4 `sda34` first (ARCHITECTURE.md).
- **Provisioning written into a fresh rootfs:** static `usb0` network,
  `serial-getty@ttyGS0`, sshd with `PermitRootLogin yes`, empty fstab,
  `DisableSandbox` for pacman, `1.1.1.1` resolver, build-epoch clock set,
  a oneshot `install-kexec.service` + `/usr/local/sbin/kexec-boot`
  (kernel has `CONFIG_KEXEC=y`; park patch 0005 is the CPU_OFF safety net),
  and the fastcharge udev rule (2.10). Services added after the fork point
  are in section 3.5-3.7.

## 3. Post-fork implementations (the delta)

### 3.1 Scanout flip queue — "black strobe" fix (`522fe41`) — port

- **Problem:** when a new flip arrived while one was pending, the driver
  fired the pending flip's completion event immediately ("superseded") even
  though that buffer was never displayed. Mutter uses flip events for
  buffer-age damage tracking; being told a buffer landed that did not
  corrupts its damage model — whole-screen black strobing whenever a
  frequently-repainting window (Mission Center, window drags) forces
  recomposites.
- **Implementation:** `x2100` gains `pend_next` state (fb ref, event,
  address, size) under `drm.event_lock`. A superseding flip is now queued;
  when the pending flip completes, the queued flip is programmed to the
  DPP DMA registers + `SHD_REG_UP_REQ` and takes over the pending slot. If
  a third flip arrives, the middle one's event is completed honestly at
  drop time. Disable flushes any queued flip the same way. Our driver was
  the pre-fix version byte for byte (1110 vs 1170 lines; diff is exactly
  these hunks) until the `beta` branch ported v1 + the v2 list queue (#5).
- **Also in `f166eeb`** (corrected attribution, 2026-12-18; `522fe41` touched
  only the scanout hunks plus DVFS config/service): the DP CRTC
  `atomic_flush` completes the flip event immediately when the CRTC is
  disabled or the link untrained, instead of arming a vblank event that can
  never fire (the dock-unplug wedge in 2.5). Also ported on `beta` (#5).
- **Caveats:** only one queued flip is kept; dropped flips still complete
  their events (necessary, but mutter sees a completed-but-undisplayed
  buffer in that rare path). Refcounting relies on
  `drm_framebuffer_get/put` under `event_lock` — correct as written, fragile
  to future edits.
- **Improvements:** when porting, keep the three hunks together (struct
  fields, completion path, supersede path, disable path); consider a
  `drm_test` fake-driver unit test for event ordering upstream-style.

### 3.2 Scanout 64-bit DMA mask (`e7fe155`) — port

- One line: `dma_coerce_mask_and_coherent(dev, DMA_BIT_MASK(32))` →
  `DMA_BIT_MASK(64)` in the scanout probe. Imported/GBM buffers above 4 GiB
  previously bounced through swiotlb and failed (`swiotlb-full` warnings,
  Panfrost faults with the mesa-g78 build).
- The same commit adds unused DRM includes to `panfrost_drv.c`/
  `panfrost_device.h` (leftover from dummy-KMS experiments that hung boot
  and were reverted; harmless but dead). Port the mask line, not the
  includes.
- **Improvement:** drop the dead includes when regenerating `0100`.

### 3.3 GPU clock reporting, profiling, fdinfo (`d048173`, `0bec207`, `f957b13`) — port

- **Problem:** with no devfreq, `pfdevfreq.fast_rate`/`current_frequency`
  are 0, so Panfrost fdinfo reported `drm-maxfreq-*: 0 Hz` /
  `drm-curfreq-*: 0 Hz` (measured on `o1s` today).
- **Kernel fix:** in `panfrost_gpu_show_fdinfo`, fall back to
  `clk_get_rate(pfdev->clock)` when the devfreq rates are unset.
- **Userspace:** `gpu-profile.service` writes `1` to
  `/sys/class/drm/card*/device/profiling` after udev settles, enabling
  per-engine time accounting in fdinfo (`drm-engine-*: ns`) for System
  Monitor / `nvtop`. (Commit `f957b13` fixed the `$f` escaping in its
  `ExecStart`.)
- **`o1s` status:** `profiling` exists on the Panfrost card and reads `0`;
  fdinfo frequency keys read `0 Hz` — both halves of this fix are missing.
- **Improvements:** none needed beyond porting; note the service is a
  no-op on kernels without the attribute (glob + `[ -e ]` guard).

### 3.4 Mesa G78 payload and session environment (`21df15f`) — skip on `o1s`

- **What:** `mesa/mesa-g78.tgz` (7.5 MB) — a prebuilt Mesa 26.2.4 tree
  (`libgallium-26.2.4.so`, `libEGL_mesa`, `libgbm`, `dri_gbm.so`, headers,
  `drirc` defaults, glvnd vendor JSON) built with the G78 model patch
  (2.6), installed to `/opt/mesa-g78` by `tools/pushroot.sh` over SSH
  (`sshpass -p root scp/ssh`, untar on device). `rootfs/rootfs.sh.in`
  writes `~alarm/.config/environment.d/mesa-g78.conf` pointing
  `LD_LIBRARY_PATH`, `LIBGL_DRIVERS_PATH`, `GBM_BACKENDS_PATH` and
  `__EGL_VENDOR_LIBRARY_FILENAMES` at `/opt/mesa-g78`.
- **Why upstream needed it:** stock Mesa lacked the G78 model (2.6);
  with the payload, GL apps render on Mali-G78 and GNOME composites via
  Mesa kmsro (render on Panfrost, scanout on DECON). Upstream's own
  `e7fe155` commit note is more nuanced: mutter rejects render-only
  Panfrost, so internal-display compositing stayed llvmpipe while apps got
  the GPU; the later README claims kmsro compositing for the DP path.
- **Why skip here:** our stock `mesa 26.3.1` already reports the
  Mali-G78 model natively (section 2.6) — importing the payload would
  downgrade Mesa and shadow system `libEGL`/`libgbm` session-wide, coupling
  every app to a hand-built tarball. The env file also only exists on the
  tarball-push path; installs via `rootfs.img` would dangle.
- **Improvements (for anyone who must ship a Mesa payload):** replace the
  tarball + `sshpass` install with a pinned, checksummed package built by
  a script in-tree; scope the env to the graphics session instead of the
  whole user session; never put a root password on a command line.

### 3.5 GPU fixed clock and ZRAM (`4f44422`, `d048173`) — port

- **GPU clock:** `g3d_clk_stub` 400 → 600 MHz in the DTS. This is the
  *reported* rate only — the real G3D clock is firmware-managed and the
  stub has no OPPs. Stock boosts to ~700 MHz; 600 stays below max with no
  thermal trips configured. Our DTS still reports 400 MHz.
- **ZRAM:** new `kernel/config/t2s-perf.fragment` (`CONFIG_ZRAM=y`,
  `CONFIG_ZRAM_BACKEND_LZ4=y`, merged by `tools/build.sh`), plus
  `zram-setup.service` (algorithm → 2 GiB disksize → mkswap →
  `swapon -p 100`) and `99-t2s-perf.conf` (`vm.swappiness=100`,
  `vm.page-cluster=0`).
- **Caveats:** 2 GiB fixed is ~36% of usable RAM regardless of pressure;
  swappiness 100 with zram is the intended "compress instead of stall"
  tuning, but on a device whose only swap is zram it can also mask memory
  leaks until OOM. No zram usage statistics are surfaced anywhere.
- **Improvements:** size disksize as a fraction of RAM in the service;
  watch `/sys/block/zram0/mm_stat` during the port test; keep
  `swappiness`/`page-cluster` scripted (they are the actual fix, ZRAM alone
  is inert without them).

### 3.6 nvtop GPU monitor (`596f9e3`, `cfce759`, `a52a340`) — adapt

- **What:** a prebuilt `nvtop` binary (530 KB) + `nvtop.desktop` entry,
  installed by `pushroot.sh` to `/usr/local/bin/nvtop`. Source patch:
  `tools/nvtop-t2s.patch`.
- **Patch contents:** (a) marketing name override — `gpuid & 0xf00f ==
  0x9002` → "Mali-G78 MC14"; (b) a G78 model row (`0x9002` →
  `get_num_eng_bifrost` returning 2: vertex-tiler + fragment slots);
  (c) utilization computed from fdinfo engine-time (`fake_cycles =
  gfx_engine_used * 600 / 1000`, i.e. ns→cycles at the nominal 600 MHz)
  because Panfrost `drm-cycles` advance far slower than clock×time on this
  SoC and truncated to 0%; (d) GPU temperature read from the `g3d` thermal
  zone.
- **Caveats:** the binary is opaque (no build script; the patch is the only
  source of truth); 600 MHz is hardcoded in the util math (must track
  3.5's stub if it ever changes); utilization reads 0 unless profiling is
  enabled (3.3). System Monitor/Mission Center enumerate GPUs via Vulkan,
  which G78 lacks — hence `nvtop`.
- **Improvements:** build `nvtop` from the patch in `tools/` with a pinned
  upstream version + checksum instead of shipping a binary; derive the
  nominal rate from fdinfo `drm-maxfreq` once 3.3 lands.

### 3.7 CPU DVFS: `t2s_acpm_cpufreq` (`d048173` → `65ad35f`) — adapt, phase separately

> **Superseded (2026-12-17, see 3.12):** the "transitions corrupt userspace,
> never ship dynamic governors" conclusion below was root-caused to the
> step-worker pipelining FREQ_REQs into ACPM channel 5 during firmware
> ramps. The v4 synchronous driver plus the ACPM log-silence fix shipped
> `schedutil` as the upstream default. The timeline below is kept as
> history through `65ad35f`; the current shipped state is in 3.12 and the
> revised port is issue #6.

The most involved post-fork work, and the riskiest to port. Timeline:

1. **v100 hung at boot** (cpufreq built-in, ~6 s hang, unreachable). v101
   removed cpufreq entirely ("SAFE = v97-equivalent") — cpufreq stayed out
   until the retry cycle below.
2. **v124 retry as a module:** built-in registration hung boot three times;
   the driver is now `obj-m`, loaded from systemd after `local-fs.target`
   (z3s pattern). `CONFIG_MODULES=y` in `t2s-dvfs.fragment` with the
   ABOX-referenced symbols pinned `=y`.
3. **v2 "display-first" (`d048173`, `2852edb`):** default `live_dvfs=0` —
   `.target_index` returns `-EINVAL` (zero ACPM access, so governors cannot
   lie about `scaling_cur_freq`; the initial `.get` value sticks),
   `.get` returns cached boot OPPs. `CONFIG_MODULE_UNLOAD=y` added.
4. **Units bug (`cdbc9e3`):** frequency tables held MHz numbers where the
   cpufreq core expects kHz — `scaling_cur_freq` read 1066 kHz (0.00 GHz).
   Fixed to real kHz.
5. **Live mode (`522fe41`):** with `live_dvfs=1`, ACPM `set_rate` on DVFS
   channel 5 works; benchmark claim: big cluster 6.1M → 15.9M loop
   iterations at 1040 → 2808 MHz. This commit's service used `ondemand`.
6. **Shipped config (`65ad35f`, README v125):** frequency *transitions*
   corrupt userspace on this hardware — JVM fatals (Minecraft C1 compiler)
   even with 1-OPP-step ramping, `gnome-shell` segfaults under ondemand —
   while fixed frequencies at the same OPPs are stable. Shipped service
   therefore uses the **userspace governor with fixed boosted freqs**:
   little 1066 MHz, mid 1560 MHz, big 2208 MHz. Dynamic scaling is
   deliberately not used.

Implementation facts (from `kernel/drivers/cpufreq/t2s_acpm_cpufreq.c`):

- Three policies over ACPM DVFS channel 5: A55 ids 2 (cpu0-3), A78 id 3
  (cpu4-6), X1 id 4 (cpu7). Tables are vendor ECT OPPs from the live DT:
  A55 177-2392 MHz (22 steps), A78/X1 177-2990 MHz (28 steps). Cached boot
  OPPs: 1066/1040/1040 MHz. `cpuinfo.max_freq` is capped mid-table
  (1482/1560/1560 MHz) "until thermals at higher OPPs are measured".
  Flags: `NEED_INITIAL_FREQ_CHECK | HAVE_GOVERNOR_PER_POLICY`, generic
  verify, 2 ms transition latency.
- **Inconsistency to resolve before porting:** the service requests
  2208 MHz on the X1 policy, but the driver caps `cpuinfo.max_freq` at
  1560 MHz — the request is presumably clamped, so the advertised
  "big 2288 MHz" boost (README) cannot be verified from the shipped code.
  The `.ko` also shipped caps at those values.
- **Second inconsistency (build precedence, 2.2):** the `0100` patch at
  HEAD carries a newer driver variant with a step-limited DVFS worker
  (ramp one OPP per 2 ms `delayed_work`, `want_khz` tracking, cancel-on-
  exit). But `tools/build.sh` copies `kernel/drivers/cpufreq/
  t2s_acpm_cpufreq.c` (the simple direct-`set_rate` variant) over it after
  applying patches. The step worker is dead code in practice, and the
  shipped `.ko`'s strings (`set_rate cl%u`) confirm the simple variant is
  what runs. Decide one variant before porting; do not carry both.
- **Port-blocking facts for `o1s`:** our kernel has no cpufreq at all
  (`/sys/devices/system/cpu/cpufreq` empty, module never installed —
  our `build.sh` already builds and copies the `.ko`, but nothing loads
  it); the upstream prebuilt `.ko` has vermagic `7.3.0-rc5` vs our
  `7.3.0-rc5+`, so it must be recompiled, not copied. `.ko` persistence
  upstream: `pushroot.sh` installs it to `/usr/local/lib/` and restarts
  `t2s-cpufreq.service`.

**Improvements / porting rules:**

- First boot with `live_dvfs=0` (display-only) and verify
  `scaling_driver`/`scaling_cur_freq`; only then try fixed freqs.
- Never ship `ondemand`/`schedutil` until the transition-corruption root
  cause is understood (suspects: voltage rail not ramped with frequency by
  ACPM firmware, or a DVFS notification race). Fixed-freq userspace is the
  safe shipped state.
- Align caps and service values, and read back `scaling_cur_freq` after
  `scaling_setspeed` in the acceptance test; watch the thermal zones
  (there are no thermal trips wired to cpufreq — no `powercap`/cooling).
- Move the hardcoded tables to the DTS (`operating-points-v2`) when the
  driver next changes; keep the module (never built-in) pattern.

### 3.8 Sensorhub attempt (`bf31a0b`) — experimental, parked upstream

- **Goal:** get the stock Android `lhd` daemon to drive the BCM47755 hub
  (2.13), since mainline has no BBD loader for it.
- **Kernel/DTS changes:** `clk_spi7` stub corrected 400 MHz → 26 MHz (real
  USI17 source is the 26 MHz OSC; the wrong stub made the SPI prescaler
  ~15× too slow); new fixed `clk_pdma0` (200 MHz) and a PL330 DMA
  controller (`dma-controller@1a510000`, SPI 38, 8 channels) wired to SPI7
  (`tx` = ch17, `rx` = ch16); sensorhub SPI capped 25 → 6 MHz with 1 µs
  CS setup/inactive delays; `CONFIG_PL330_DMA` etc. added (in
  `t2s-dvfs.fragment`, oddly); SSP patch variant switched
  `SENSORS_SSP_UNBOUND` → `SENSORS_SSP_R9S` (new Kconfig bool); BBDPL
  buffer tweaks (`BCM_SPI_WRITE_BUF_SIZE` 8→64 pages).
- **Userspace harness:** `tools/android-root.tgz` (3.4 MB minimal Android
  root to run stock `lhd`) + `tools/sensorhub/lhd_shim.c`/`.so`, an
  `LD_PRELOAD`-style shim that (a) replaces bionic time calls with raw
  `clock_gettime`/`gettimeofday` syscalls (the bionic vdso parser misreads
  mainline `vdso_data` and busy-spins), and (b) stubs
  `WaitForProperty`/`AServiceManager_isDeclared` to return immediately
  (no servicemanager/property area on ALARM).
- **Result (upstream, verbatim status):** `lhd` runs; autobaud/version
  sync OK; BBD application patch download stalls at ~8% and the MCU
  asserts `ESW:CRASHED`, across PIO/DMA, bitrates, frame sizes, and both
  patch variants. No samples; GPS (same chip) likewise blocked. Parked.
- **Improvements:** trace the sync/flow-control sequence against stock
  (the `ssp_mcu_req`/`ssp_host_req` GPIOs are already in the DTS); capture
  SPI on a logic analyser during the download; do not ship an Android
  root tarball — reimplement the minimal BBD loader natively once the
  wire behaviour is understood. `o1s` carries the same SPI7/clock bug
  (`clk_spi7` still 400 MHz, sensorhub still 25 MHz), so the DTS clock fix
  alone is worth taking before any `lhd` work.

### 3.9 NFC power/clock sequencing (`f166eeb`, `f473778`) — experimental

- **clk_req-following clock gate (`f166eeb`):** instead of force-enabling
  CLKOUT1 (OSC_NFC) forever, `exynos-s2mpu.c` now follows the chip's
  `clk_req` GPIO (stock `pn547_wake_irq_handler` behaviour): a threaded
  IRQ on both edges updates PMU_ALIVE `0xa0c` bit 0 (active-low: 0 = on).
  DTS adds `nfc-clk-req-gpios = <&gpa4 1 IRQ_TYPE_EDGE_BOTH>` to
  `s2mpu-subsys`. Missing GPIO ⇒ clock stays on (logged).
- **Session-gated `pvdd` (`f473778`):** DTS drops
  `regulator-boot-on`/`regulator-always-on` from `nfc_pvdd` and adds
  `vcc-supply = <&nfc_pvdd>` to the NFC node; `nxp-nci/i2c.c` gains a
  `vcc` regulator handle — enabled at probe, re-enabled before VEN release
  when leaving COLD (10 ms settle), disabled on COLD. `core.c` adds a
  proprietary `FW_CFG` command (opcode `0x28`, payload `{0x00, 0xff, 0xff}`:
  clk_type=0, clk_speed auto, clk_req enabled, with a response handler
  taking status from byte 0) sent in `post_setup` before the RF config.
- **Result (both commits say it):** "PLL still unlocked, parked." Tag
  detection still unconfirmed; userspace (neard) still owed.
- **`o1s` status:** `nfc_pvdd` is `enabled` and CLKOUT1 already reads on
  (`CLKOUT1 after=0x0`), yet the probe dies earlier with
  `nxp-nci_i2c 2-002b: NFC: Read failed with error -121` — the chip does
  not answer at all, so FW_CFG/clk_req refinements cannot help until basic
  VEN/FW/clock/power sequencing answers an I2C read.
- **Improvements:** logic-analyser capture of SCL/SDA + VEN + FW + clk_req
  at CORE_INIT; verify GPIO polarities (`enable-gpios` gpg0-1,
  `firmware-gpios` gpp13-1) against stock; expose a clk_req edge counter
  in debugfs; only then retest `f473778`'s sequencing.

### 3.10 Documentation and release updates (post-fork)

`8fd8cdf`/`01dda64`/`cbd9a19`/`0337929`/`28a5b25`/`0667b6c` are README and
`docs/DP_OUT.md` updates only: DP-out screenshot, replug/primary-display/
unplug caveats (2.5), the kmsro-compositing correction, and the v125 status
refresh. Useful as issue-grade references; no code to port. Note upstream
`docs/build-and-flash.md` still names a `v112` DTS and `v119` artifacts —
stale against the v125 release (3.1 table).

### 3.11 Onboard audio AP-direct speakers (`fd36938`, `d95910a`) — adapt staged (issue #11)

- **What:** upstream abandoned the vendor ABOX DSP path (2.12) in favour of an
  AP-direct, firmware-less route: `RDMA8 -> SIFS1 -> UAIF2` driven by the AP,
  bypassing DSP topology loading entirely. Both CS35L41 amps play clean
  tone/music in GNOME/PipeWire on `t2s` (hardware-verified).
- **How the breakthrough (`fd36938`) was reached:** (1) stage2 unlock —
  `request_firmware_direct("calliope_sram.bin")`, then the already-exported
  `exynos_verify_subsystem_fw("AUD", ...)` /
  `exynos_request_fw_stage2_ap("AUD")` SMCs; without it AUD DMA reads
  zero-fill. (2) rproc probe takes `pm_runtime_get_sync` on the AUD SysMMU
  before attach (mainline skips `__sysmmu_enable` when suspended). (3) SysMMU
  QCH ungate in CMU_AUD (`+0x3068/0x306c |= 3`). (4) dummy-start (ASRC8 +
  RDMA `DUMMY_START`) and SIFS/MIXP FLUSH in `prepare`. (5) `SIFS_FORMAT`
  corrected to the E2100 value `0x11`. (6) CS35L41 fixes as numbered patches
  `0006` (S32_LE RX) and `0007` (`SP_RX_WL` clamp 24), sysclk sourced from
  the UAIF in `hw_params`, TDM slots bottom=1/top=0, OneUI levels digital
  790 / analog 14.
- **Machine driver (`d95910a`):** `t2s-audio-machine.c` binds **both** amps
  (the intermediate simple-card silently dropped the top amp). Boot
  persistence via `t2s-audio.service` (`379fdad`): insmod rproc + abox2 with
  `direct_rdma=1`, wait for the card, apply levels, unmute.
- **Dead ends, do not import:** the RDMA3->MIXP bypass prototype (`f20209e`,
  paced flow silent, pop/buzz only, opaque `sram_blob.h`) and the rproc
  firmware page-table injection (`f7504ef`, hard-wedges the SoC ~1 s after
  core release; also established `ABOX_REMAP_MASK` must be `0xffe00000`).
- **Mic:** still parked (`exynos2100-vts-slif.c` streams open but capture
  starves with `ERROR_OF_MIC`; DMIC_IF `SYS_SEL`/`CONFIG_SLAVE` work and
  LDO30 findings in `f3917a3`/`8138ade` produced no signal yet).
- **`o1s` fit:** unusually direct — identical amps, ABOX MMIO/SysMMU/clocks,
  and the stage2 SMC helpers already exist in our `0100`. Stage 0 is free:
  disabling vendor ABOX/MADERA in config kills our `abox_tplg.bin` storm
  (2.12) immediately. Stage 1 needs the `abox_rmem` reg corrected to the
  low bank (`<0x0 0x8d800000 ...>`, ours points at `0x88d800000` — verify
  against the stock live DTB first), rebuilt modules (vermagic), and
  `calliope_sram.bin` installed on-device only (never committed). EL2 SMC
  calls can wedge the SoC in adjacent experiments: keep a fallback boot
  image and the USB recovery path.

### 3.12 DVFS v4 + schedutil, GPU devfreq, scanout list queue (`4a777c0` → `acefa6c`) — adapt (issues #5, #6, #10)

- **Chronology:** fixed clocks raised (`c7e0a9d`, superseded in 14 min) ->
  synchronous cpufreq v4 with >=5 ms settle and `cmd[3]=0` (`0008`),
  `ondemand` with `scaling_max_freq` caps (`4a777c0`) -> scanout rebuilt as
  a cap-16 **list** queue (`0200`, `932ac4e`) -> `schedutil` default plus
  GPU ACPM clock provider + OPP devfreq (`aa248a3`, gaps fixed `8c799a8`) ->
  reverted to `ondemand` over flicker (`1286885`) -> **`schedutil`
  restored** (`83eb4c7`) -> GPU pin 585->676->767 MHz (`698b337`/`acefa6c`).
- **Root causes, finally separated:** (a) userspace corruption came from the
  v2 step-worker pipelining FREQ_REQs into ACPM ch5 during FW voltage/PLL
  ramps — fixed by one synchronous request under a mutex; (b) black strobing
  from the single-deep v1 flip queue — fixed by the list queue; (c) the
  `schedutil` flicker regression was ~125 lines/s of ACPM `dev_info`
  transfer logs stalling the compositor — fixed by `dev_info`->`dev_dbg`
  (one line; our `0100` still has the `dev_info`, issue #10).
- **Shipped state at HEAD:** `CONFIG_CPU_FREQ_DEFAULT_GOV_SCHEDUTIL=y`,
  service forces schedutil with ceilings 1560/2288/2608 MHz over driver
  tables capped 2210/2808/2912 MHz, `live_dvfs=1` in service (module
  default 0). GPU: ACPM provider (`clk-t2s-acpm-gpu`) + OPPs 130-858 MHz,
  devfreq governor `userspace` pinned 767 MHz; the DTS stub at 600 MHz is
  unused. Stock PSCI idle-states (`83da70c`) are in-tree but C2 was never
  observed entering — benefit unproven; take only the cpuidle hunks from
  that commit, never its camera DTS nodes.
- **Caveats / upstream inconsistencies (do not copy blindly):** README and
  `PROJECT_STATUS.md` still say ondemand/585 MHz; all nine GPU OPPs carry a
  synthetic identical 850 mV; no thermal trips or cooling linkage to
  cpufreq/devfreq anywhere; 767 MHz was validated at idle only (48 °C);
  the debugfs `gpu_rate` writer bypasses the 5 ms settle discipline; the
  cap-16 overflow still completes the oldest event undisplayed.
- **`o1s` plan:** issue #5 starts the GPU pin at 585 MHz and ports
  `522fe41`+`0200` as one patch over our pre-fix scanout; issue #6 adopts
  exactly one v4 driver variant, first boot with `live_dvfs=0`, and treats
  the ACPM log silence (#10) as a prerequisite.

### 3.13 NFC working end-to-end (`2fb28ef`) — adapt (issue #12)

- **Two distinct bugs, both fixed:** (1) the `-121` (`-EREMOTEIO`) probe
  failures came from a spurious CORE_MODE IRQ right after `request_irq()`
  setting `hard_fault` in COLD mode, poisoning every later read — fix is
  patch `0300` (`-ENXIO` ignored in COLD, clear `hard_fault` on mode set,
  VEN cold-boot delay 10-15 ms -> 300 ms, header-read retries). Our `0100`
  never patches `nxp-nci/i2c.c`, so this path is live on `o1s` too.
  (2) the RF PLL never locked (NTF `0x121`) because the `clk_req` cell used
  `IRQ_TYPE_EDGE_BOTH` (bit0 = ACTIVE_LOW, inverting the request) and
  `gpa4-1` had no pinmux — fix is `f166eeb` (s2mpu follows `clk_req`) plus
  `GPIO_ACTIVE_HIGH` and an `nfc_clk_req` EINT group in the DTS.
- **NCI sequencing (`0301`/`0302`):** FW_CFG handler moved to `prop_ops`,
  stock BLK_21 appended, A044/A062 sent as raw frames (the `u16` config IDs
  truncate through `nci_set_config()`), rejected runtime clock commands
  dropped in favour of factory EEPROM config; the second CORE_RESET_NTF no
  longer completes INIT early. Note `0301` deletes the parked `f473778`
  runtime `clk_type=0` config — port `0301`, not `f473778`'s FW_CFG.
- **Verified level:** clean DEV_UP/DOWN cycles, ISO14443A target with UID,
  zero PLL-unlock NTFs; `tools/nfc-read.py` content-read verified on an
  NTAG (`4e1fe93`). `nfc-write.py` has no explicit hardware-verified claim.
  `nfc-polld` (`6cdd9c1`/`7cd1527`) adds tap -> notification/URI handling.
- **`o1s` adaptation:** hand-rebase `0301` onto our pre-`f473778` `core.c`
  (no `prop_ops` yet); add the pinmux group and flag fix; session-gated
  `nfc_pvdd` from `f473778` is optional (keeping always-on makes the new
  optional `vcc` a no-op); polld hardcodes user `alarm`/uid 1000 — adapt to
  the `o1s` user. Tools are source-only Python, no blobs.

### 3.14 TEE / fingerprint (`53b142f`..`bde9138`) — experimental, skip for now

- **Works:** tzdev (TEEGris client, ~15k lines) loads built-in, EL3 SMC
  handshake completes, `/dev/tzdev` appears, and the glibc TEEC client can
  PREPARE+OPEN+INVOKE EL3-resident TAs; tzdaemon/propserv auto-start
  verified (`beb345d`).
- **Parked:** file-based TAs (FINGER, GATEKEEPER, driver TAs) always fail
  `TEEC_ERROR_SECURITY` at the EL3 ACSD gate (`get_tapp_status` ->
  `verify_ta_image`), and every upload path for the genuine `startup.tzar`
  container panics EL3 userboot. Fingerprint is parked permanently at
  stage-1a: the qbt2000 driver probes and toggles LDO24, but SPI2/USI2 is
  TZASC/secure-guarded (SW_CONF writes hang the fabric in every clock
  configuration) and no finger events flow. Retained upstream: the qbt2000
  sources (sensor disabled in DTS), patch `0304` PERIC0 clocks (strip its
  `t2s_mark` debug hooks if ever touched), binder config fragment.
- **`o1s` disposition:** skip. It needs proprietary payloads that this repo
  must never vendor (`startup.tzar`, `tee-runtime.tgz`, section 4), our DTS
  has no `teegris` node yet, and the fingerprint gate is EL3-side — it will
  not unlock on `o1s` either. Resident-TA research only, as a separate
  experiment.

### 3.15 Camera reverted, poweroff, partitions, modem (`83da70c`..`9fa628b`) — mixed

- **Camera: skip (fully reverted).** The CMGP/USI1 clock experiments
  (`0306`/`0307`/`0308`) hung boot in CCF registration or lost writes
  during the gated window; a Ghidra pass over LK found no missing step.
  `dd1f69c` deleted all three patches and the DTS nodes, restoring the
  known-good v113 baseline. Nothing to port; the transferable lesson is
  that some sysreg/SW_CONF slices are secure-guarded and hang the fabric
  when written (same finding as fingerprint SPI2, 3.14).
- **Poweroff: port (issue #10).** `4969499` clears WTSR/SMPL, clears
  `INST_ACOK` by default (`acok_restart=1` restores stock), applies the NPU
  gate workaround and VGPIO drain, then spins forever instead of returning
  to PSCI `SYSTEM_OFF` — which reset the SoC, the bug our current driver
  still has. Hardware-verified on `t2s` only; verify on `o1s`.
- **Charger boot: docs only.** LK appends `androidboot.mode=charger` only
  in its LPM path, never to our DT bootargs, and no PMIC register
  distinguishes charger boot from key boot (`20aa4e8`); the charge-menu
  experiment was reverted (`e82adef`) and never existed here.
- **`PARTITIONS.md`: adapt rules, never the map.** The t2s LUN numbering
  (boot `sda13` only raw target, `sda31` cache file-level, `sda34` userdata
  file-level, everything else NEVER TOUCH) was written after an `mkfs`
  optics incident. LUNs differ on SM-G991B; regenerate any `o1s` map from
  on-device `lsblk` PARTLABEL+size. Our `tools/flash.sh` already enforces
  boot-only writes.
- **Modem: experimental, docs-only.** Six commits document the CP boot
  flow (radio TOC decoded: BOOT/MAIN/VSS/NV/OFFSET/INFO; load via
  `IOCTL_LOAD_CP_IMAGE` into SHMEM_CP; SMC mode 0 boots the CP; mode 5
  verified `ret=0` via a local `t2s_cp_smc.ko` that is **not in the repo**).
  There is no code to port, CP firmware is never executed, and nothing may
  be copied from or written to `radio`/`efs`/`sec_efs`/`cpefs`.
- **Generic small ports from `f20209e`:** MUIC fixed-PDO 9 V/15 V
  fast-charge selection is board-generic and portable; the DP pitch-aware
  `SRC_SIZE` fix is deferred until DP-out is proven on `o1s` (issue #8),
  as it needs the 3-arg `t2s_dp_ext_*` call sites in `0100`.

## 4. Binary payloads shipped upstream (provenance)

| Payload | Size | Contents / role | Reproducibility |
| --- | --- | --- | --- |
| `mesa/mesa-g78.tgz` | 7,520,277 B | Mesa 26.2.4 + G78 model, for `/opt/mesa-g78` (3.4) | tarball only; no build script or hash in-tree |
| `tools/nvtop` | 529,912 B | GPU monitor built from `nvtop-t2s.patch` (3.6) | patch in-tree, binary opaque |
| `tools/t2s_acpm_cpufreq.ko` | 12,600 B | cpufreq module v4 (3.12; was 10,424 B at `5fe7ec5d`) | vermagic `7.3.0-rc5` — will not load on `7.3.0-rc5+` |
| `tools/android-root.tgz` | 3,369,637 B | minimal Android root for stock `lhd` (3.8) | opaque |
| `tools/sensorhub/lhd_shim.so` | 67,936 B | time/property shim (3.8) | source `lhd_shim.c` in-tree |
| `tools/tee-runtime.tgz` | 13,214,091 B | Bionic tzdaemon runtime + stock TA files incl. FINGER/GATEKEEPER (3.14) | proprietary stock binaries — never vendor |
| `kernel/drivers/misc/tzdev/startup.tzar` | 6,159,648 B | genuine TEE startup container extracted from stock BL tar (3.14) | proprietary; presence panics the tzdaemon loader at boot |
| `tools/tzdev.ko` | 179,432 B | tzdev module (3.14) | prebuilt, upstream vermagic — rebuild if ever used |
| `tools/*.ko` audio set | 8,776–40,560 B each | `clk-t2s-acpm-gpu`, `exynos2100_abox_rproc` (34,152 B), `snd-soc-exynos2100-abox2` (28,872 B), `exynos2100-vts-slif` (17,024 B), `t2s-audio-machine` (10,520 B), `qbt2000_common` (40,560 B), `qbt2000_spidev` (20,344 B) | all prebuilt with upstream vermagic — rebuild from the in-tree sources, never copy |

Total new binary payloads since the fork point: ~32 MB. None are present in
our tree, and none may be added (see the rule below).

Rule for `o1s`: never flash or install a prebuilt binary from upstream —
rebuild from the in-tree patch/source against our pinned kernel/Mesa, or
skip the feature. The cpufreq module is the concrete example (vermagic).

## 5. `o1s` adaptations already present (do not overwrite)

- DTS: touch rails, battery capacity, haptics, panel variant (2.3);
  DWC3 quirks (issue #3, not upstream).
- Boot: native ext4 `/dev/sda34` tried before `rootfs.img`/tmpfs
  (`rootfs/rootfs.sh.in`); build-time DTB/Image invariant greps.
- On-device (not yet scripted in `rootfs.sh.in`): `o1s-wireless-rebind.service`,
  NetworkManager `10-unmanage-usb0.conf`, GNOME 51.2 / Mesa 26.3.1 stack,
  and a dedicated non-root user (upstream provisions `alarm`/`root`).
- Kernel config gaps upstream shares: neither tree enables
  `CONFIG_USER_NS` (so `colord`/`upower` fail `217/USER` under
  `PrivateUsers=` on `o1s`, and would on `t2s` too) or `CONFIG_CGROUP_PIDS`
  (systemd `pids.max` warnings). Fix once, upstream-agnostic.
- Missing CRLF guard (2026-12-17 refresh): upstream `c619f31` marks
  `kernel/patches/0100-t2s-intree.patch` as `-text` in `.gitattributes` to
  keep its CRLF BBD headers byte-exact; ours has no such exemption, so a
  Windows checkout/commit silently strips them. Fix in issue #10, before
  any `0100` re-sync.
- ACPM transfer logging: our `0100` still carries the per-transfer
  `dev_info("t2s: ch %u buffer xfer...")` that upstream silenced to
  `dev_dbg` (`1286885`) — prerequisite for dynamic governors (#6, via #10).
- Audio hardware is shared, not divergent: `o1s` amps (`cs35l41@40/41`),
  ABOX MMIO, SysMMU AUD and clocks match upstream's working AP-direct
  stack (3.11); only the vendor-ABOX config/DTS state differs.

## 6. Porting plan for `o1s` (phased)

| Phase | Items | Acceptance |
| --- | --- | --- |
| 0 — quick wins (#10) | `.gitattributes` `0100 -text` (3.15), ACPM `dev_info`->`dev_dbg`, stay-off poweroff (3.15) | attr exemption present; no `buffer xfer` lines under load; poweroff stays off with/without VBUS on `o1s` |
| 1 — display/perf (#5) | scanout list queue `522fe41`+`0200` as one patch (3.12), DMA 64-bit (3.2), fdinfo fallback + `gpu-profile` (3.3), GPU ACPM devfreq starting at 585 MHz, ZRAM + sysctls (3.5), DWC3-quirk rebuild + hub retest (#3); DP pitch deferred to #8 | no black strobing under a repainting window; `swapon` shows zram; `profiling=1`, fdinfo non-zero Hz; devfreq `cur_freq` + g3d temp sane under load; USB 2.0 hub + FS HID survives |
| 2 — cpufreq (#6) | v4 synchronous driver only + patch `0008`, `schedutil` default (3.12, supersedes 3.7 fixed-freq plan), aligned caps/ceilings validated thermally on `o1s`, `live_dvfs=0` first; requires #10 | policies registered; `scaling_cur_freq` true kHz readback; governor A/B flicker-free; dynamic-governor soak with thermal zones in range; fallback boot image kept |
| 3 — audio (#11) | stage 0 vendor ABOX off; stage 1 AP-direct stack (3.11) with rebuilt modules, `abox_rmem` low-bank fix, on-device `calliope_sram.bin`; stage 2 boot service | no `abox_tplg.bin` storm/stalls; clean sound from both onboard amps; levels reapplied after reboot |
| 4 — NFC (#12) | patches `0300`-`0303` hand-rebased + s2mpu `clk_req` hunk + `gpa4-1` pinmux (3.13), Python read/write/poll tools adapted to the `o1s` user | clean DEV_UP/DOWN, zero PLL-unlock NTFs; NTAG read verified; tap notifications work |
| 5 — monitoring (optional) | build `nvtop` from `tools/nvtop-t2s.patch` with pinned version + checksum (3.6, 4); `t2s-profile` TUI optional | shows Mali-G78 MC14, g3d temp, non-zero util with profiling on |
| 6 — experiments (skip/document) | TEE/fingerprint (3.14), camera (3.15), modem (3.15), sensorhub `lhd` study (3.8), DP-out region-claim fix (2.5) | no payloads imported; SPI SCLK measured correct (sensorhub only, if ever); DP connector on a real monitor (#8) |

## 7. Cross-cutting improvements (both trees)

- Sync by subsystem, never wholesale: cherry-pick from `5fe7ec5d..HEAD` per
  thread (3.11-3.15). A wholesale `0100` replacement silently drops the
  `o1s` DTS/config deltas and re-imports reverted experiments; if `0100` is
  ever replaced, add the `-text` exemption first (3.15) and re-apply the
  `o1s` deltas (board compatible, touch rails, battery, DWC3 quirks).
- Trust upstream code over upstream docs: the `v126` README/`PROJECT_STATUS`
  lag HEAD by 62 commits and still describe superseded configurations (3.12).
- Wire thermal trips before raising ceilings: neither tree links cpufreq or
  GPU devfreq to thermal zones/`powercap`, so every raised pin is validated
  only by watching the zones by hand (3.12).
- Split `0100` (327 files here, 330 upstream) into per-subsystem patches
  with a regeneration script; apply-check against the pinned base in CI.
  The cpufreq dual-variant drift (3.7) is what monoliths produce.
- Assert load-bearing config in `build.sh` (ZRAM, cpufreq governors,
  `USER_NS`, `CGROUP_PIDS`) the way `o1s` already asserts DRM symbols.
- Replace hand-copied `.ko` files with `modules_install` + `depmod`;
  vermagic mismatches then fail at build time, not at `insmod`.
- Script on-device state (`logind` power-key, wireless rebind, usb0
  unmanaged, rfkill unblock) into `rootfs.sh.in` and an idempotent
  installer for existing installs — upstream has the same gap for
  `HandlePowerKey`.
- Remove default-credential SSH installs (`sshpass -p root`) from
  provisioning flows.
- Upstream docs hygiene: refresh `build-and-flash.md` artifact names;
  date-stamp `AUDIO_STATUS.md` (still describes November state).

## References

- Upstream: https://github.com/jimmycarles9991-glitch/t2s-mainline-linux
  (commits cited by short hash; key ones: `5fe7ec5d` fork point,
  `522fe41` flip queue, `e7fe155` DMA mask, `d048173` cpufreq v2/fdinfo/ZRAM,
  `65ad35f` fixed-freq service, `bf31a0b` sensorhub, `f473778` NFC;
  2026-12-17 refresh: `fd36938`/`d95910a` AP-direct audio, `932ac4e` scanout
  list + `0200`, `83eb4c7` schedutil restored, `acefa6c` GPU 767 MHz pin,
  `2fb28ef` NFC working, `4969499` stay-off poweroff, `dd1f69c` camera
  revert, `9fa628b` modem M2 documentation).
- Local: [`ARCHITECTURE.md`](ARCHITECTURE.md),
  [`PITFALLS.md`](PITFALLS.md), [`STATUS.md`](STATUS.md).
