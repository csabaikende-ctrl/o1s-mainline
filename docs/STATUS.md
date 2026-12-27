# Project Status

> 🇧🇷 [Português](pt-BR/STATUS.md)

## Current State (2026-12-25)
Mainline Linux `7.4.0-o1s4+` boots on the Samsung Galaxy S21 (`SM-G991B`, `o1s`) from the
RECOVERY partition (Volume Up + Power), so Android stays on `BOOT` and keeps working. The root
filesystem is either served by the PC over USB (tethered, `tools/tether-root.sh`) or a loop image
on Android's userdata (native, installed by the S21 Linux Helper app). The phone runs Arch Linux
ARM with the Denial Mobile shell.

### Tested on the phone
- Display at 120 Hz, touch, backlight
- GPU: Panfrost on the Mali-G78 with the G78-patched Mesa (OpenGL ES 3.1); X11 apps use it too
  after the Mesa X11 rebuild
- Vulkan (experimental): PanVK for Bifrost v9, per app with `panvk-run`
- Wi-Fi and Bluetooth (per-phone Bluetooth address from the serial number)
- Xbox Wireless Controller over Bluetooth (model 1708): works in Steam Big Picture with `tools/controller/install-hid-microsoft.sh`, which fixes its cut-off HID descriptor including rumble (tested 27/12/2026)
- Speakers (both amps)
- Sensor hub: auto-rotate, auto-brightness, proximity
- Battery, charging, thermal throttling (`o1s-thermald`)
- Android apps and Google Play (Droidloom), Steam (native ARM64 client, Big Picture)
- Remote access: SSH over USB or Tailscale. wayvnc works only in the Phosh session: under Denial it exits at start ("Virtual Pointer protocol not supported by compositor") and restarts in a loop
- Reboot to Android from the app grid (tested 27/12/2026); download mode via `o1s-reboot download` (`reboot-mode` DT node)
- Vibrator: MAX77705 haptic over the Exynos PWM, with the PERIC0 PWM clock gate turned on at
  boot (`docs/VIBRATOR.md`; confirmed with `tools/haptics/test-vibrator.sh` on 2026-12-26)

### Built, not yet tested on the phone
- Native install end to end on a ROM without metadata encryption (tested in an emulator and
  QEMU only, see `docs/USER-GUIDE.md`)
- Charging limit and camera probe scripts in `tools/charging/` and `tools/camera/`
- Fingerprint kernel side (qbt2000 and TEEGRIS `tzdev` build only; see Blockers)

### Not working yet
- Microphone (parked upstream too: capture starves with `ERROR_OF_MIC`)
- Cameras
- Modem: calls, SMS, mobile data

## Blockers
- Stock Samsung EL2 hypervisor reserves ~1.42 GiB of RAM (`el2_earlymem`) and prevents KVM.
- Fingerprint: on the same chip, the t2s project found file-based TEEGRIS TAs rejected by the
  EL3 ACSD check and the fingerprint SPI bus guarded by the TZASC (`docs/FINGERPRINT-NOTES.md`).
- The native install needs a Miku-Picked UI build with `EXYNOS2100_METADATA_ENCRYPTION=false`
  (`docs/ROM.md`); switching between encrypted and unencrypted builds wipes data.

## Next Steps
- Rerun the Mesa X11 build on the phone (`tools/mesa-g78-x11.sh`), then remerge the native image.
- Pull the stock TEE files read-only when the phone is in Android
  (`tools/fingerprint/pull-stock-tee.sh`), for research only.
- Build the release image (`tools/make-release-image.sh`) once everything above is done.

## History
The sections below are the records of the earlier 7.3 port that booted from `BOOT` with GNOME.
They are kept for reference and are out of date.

### Verification records (7.3 port)
| System | Commit | Checks Run | Result |
| --- | --- | --- | --- |
| Arch Linux (`x86_64`) host | `265474a` | `bash -n tools/build.sh`, `python3 -m py_compile bootloader/pack.py`, kernel `Image`, `exynos2100-o1s.dtb`, `boot-o1s-mainline.img` | Pass |
| Galaxy S21 (`SM-G991B`, `aarch64`) | `265474a` | Native UFS `/dev/sda34` boot, touchscreen (`sec_touchscreen`), Wi-Fi (`wlp1s0`), Bluetooth (`hci0`), GDM/GNOME active | Pass |
| Windows host (docs only) | `522da0f` | `git diff --check`, internal docs link check, upstream blob/commit comparison for `docs/UPSTREAM.md` | Pass |
| Galaxy S21 (`SM-G991B`, `aarch64`) | `205fc56` | Headless install applied on-device; reboot verified (`gdm` inactive, watcher active, backlight 0, vtcon unbound, SSH up). Forced-DP simulation aborted: mutter timed out/crashed without a real sink; physical monitor test pending (#8) | Pass (headless), DP pending |
| Windows host (docs only) | `308ffad` | `git diff --check`, internal docs link check, upstream commit-by-commit audit `f473778..9fa628b` (audio, DVFS/GPU, NFC/TEE, camera/modem/poweroff, file-level divergence) with local spot-checks | Pass |
| Arch Linux (`x86_64`) via WSL (`beta` branch) | `f9f72f9` (#10) | Full `tools/build.sh` harness on pinned `e767a4ea` tree (dummy stock image + placeholder firmware, compile only): `Image`, modules (incl. `t2s_poweroff`), DTB, packed boot image | Pass (compile baseline) |
| Arch Linux (`x86_64`) via WSL (`beta` branch) | `dfab44a` (#5/#6/#7/#11/#12) | Same harness with all beta patches (`0001`-`0008`, `0099`, `0100`, `0101`, `0200`, `0300`-`0303`), config asserts (`schedutil`, GPU devfreq, ABOX off, audio modules), DTB asserts (DWC3 quirk); `Image` sha256 `39152f0c…` | Pass (compile only; dummy stock/firmware placeholders — rebuild with real reference image before flashing) |
| Arch Linux (`x86_64`) via WSL (`beta` branch) | `27a703e` (pre-merge review fixes) | Same full harness after review fixes (fw-hook gate, ramoops move, QCH `late_initcall`+SYSPOWER check, SLOG PA, vts-slif NULL check, CRLF BBD restore, pushroot/gpu-profile fixes); `Image` sha256 `79435522…` | Pass (compile only; dummy stock/firmware placeholders) |
| Arch Linux (`x86_64`) via WSL (`beta` branch) | `7a66259` (final pre-merge) | Same full harness after stub pstore relocation fix (ramoops `0x9a000000`) and round-3 clean review; `Image` sha256 `19beabc2…`, DTB unchanged `456474d5…` | Pass (compile only; dummy stock/firmware placeholders) |

### Next steps at the time
- Validate the `beta` branch on device (handset currently unavailable): rebuild on the Arch host with the real stock boot image and firmware blobs, flash `boot` only, then run each acceptance list — #10 poweroff with/without VBUS, #5 strobe/fdinfo/devfreq-under-load/ZRAM + hub retest (#3), #6 display-only first boot then fixed/`schedutil` soak before flipping `live_dvfs=1`, #11 both amps (verify `abox_rmem` bank against stock DTB before flashing), #12 clean DEV_UP + real tag read, #7 fresh-install Wi-Fi/BT + installer convergence. Then merge `beta` into `main` and close #5/#6/#7/#10/#11/#12.
- Verify headless mode with a physical DP/HDMI monitor attached (#8): GNOME must come up on the external display with the phone panel dark; DP-out on `o1s` is not yet hardware-confirmed. Also increase the watcher GDM retry backoff: the forced-DP simulation crash-looped mutter (no sink on the other end) and wedged D-Bus jobs for minutes.
- Optional follow-ups not yet implemented: MUIC fixed-PDO fast-charge port (`UPSTREAM.md` 3.15), building `nvtop` from patch (Phase 5), bundling built `.ko`/polld into tarball provisioning instead of the `pushroot` copy step (#7 polish).

### Blockers at the time
- Stock Samsung EL2 hypervisor reserves ~1.42 GiB RAM (`el2_earlymem`) and prevents KVM (containers via namespaces/cgroups work).
- Onboard ABOX speakers: AP-direct stack ported on `beta` (#11, compile-verified only); on-device validation pending, and the `abox_rmem` low-bank change must be checked against the stock live DTB before flashing. The onboard mic remains parked upstream. Bluetooth A2DP and USB audio work meanwhile.
- CPU DVFS: v4 synchronous `schedutil` ported on `beta` (#6) but ships display-only (`live_dvfs=0`) until the on-device soak validates thermals; flipping to `live_dvfs=1` is a post-validation commit. No thermal trips are wired to cpufreq/devfreq in either tree.
- PN547 NFC: end-to-end fix ported on `beta` (#12, compile-verified only); on-device validation (clean DEV_UP, no PLL-unlock NTF, real tag) pending.
- `CONFIG_USER_NS` is absent, so `PrivateUsers=` services fail to start (`colord`, `upower` currently `failed`); `CONFIG_CGROUP_PIDS` is absent (`pids.max` ignored by systemd).
