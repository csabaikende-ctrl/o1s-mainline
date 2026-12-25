# Pitfalls

> 🇧🇷 [Português](pt-BR/PITFALLS.md)

Curated lessons and non-obvious hardware/bring-up gotchas on `o1s` (SM-G991B).

## DWC3 xHCI host hang behind USB 2.0 hubs
- **Symptom:** High-speed USB 2.0 hubs enumerate (`usb 1-1`), but addressing a downstream full-speed HID device (`usb 1-1.1`) stalls for 10 seconds and kills the host controller (`xHCI host not responding to stop endpoint command`, `HC died; cleaning up`).
- **Cause:** Missing stock Exynos 2100 DWC3 `snps,quirk-frame-length-adjustment = <0x20>` (plus `u1u2_exitfail`, `ux_exit_in_px`, and `elastic_buf_mode` quirks) in `usb@10e00000`, causing microframe timing drift on HS-to-FS split transactions.
- **Prevention:** Keep the stock DWC3 quirks in `kernel/dts/exynos2100-o1s.dts` and verify `snps,quirk-frame-length-adjustment` is present in the compiled DTB via `tools/build.sh`.

## Superseded scanout flips must not fire their completion event early
- **Symptom:** Whole-screen black strobing when a frequently-repainting window forces recomposites (also bottom-half flicker during window drags).
- **Cause:** Firing a pending flip's completion event for a buffer that was never displayed corrupts mutter's buffer-age damage tracking.
- **Prevention:** Queue superseding flips to apply at pending-flip completion (upstream `522fe41`, see `docs/UPSTREAM.md` 3.1); only complete an event when its buffer is actually programmed, or at drop/disable as a last resort.

## Frequency transitions on Exynos 2100
- **Symptom (7.3 port):** JVM fatals and `gnome-shell` segfaults under dynamic cpufreq governors; fixed frequencies were stable.
- **Cause:** ACPM DVFS transitions done asynchronously, without enough settle time (upstream finding, 2026-12-10).
- **Prevention:** The 7.4 port uses the synchronous ACPM DVFS v4 path with `schedutil`. Too frequent changes made the UI choppy, so `rate_limit_us` is raised to 50 ms per policy (`tools/test-dvfs.sh enable`). Watch `stats/total_trans` if stutter comes back. See `docs/UPSTREAM.md` 3.7 and 3.12.

## Drivers copied by `build.sh` silently override the intree patch
- **Symptom:** A driver fix applied only inside `kernel/patches/0100-t2s-intree.patch` has no effect on the built kernel.
- **Cause:** `tools/build.sh` copies several `kernel/drivers/**` files into the tree after applying patches; the copies win.
- **Prevention:** Edit the `kernel/drivers/` copy (or remove the copy step for that file) and rebuild; upstream's cpufreq step-worker variant is dead code for exactly this reason (`docs/UPSTREAM.md` 3.7).

## `serial-getty@ttyGS0` blocks DWC3 `device` to `host` role switch
- **Symptom:** Writing `host` to `/sys/class/usb_role/10e00000.usb-role-switch/role` hangs `__dwc3_set_mode` inside `gserial_free_port`.
- **Cause:** `serial-getty@ttyGS0.service` holds `/dev/ttyGS0` open, preventing `dwc3_gadget_exit` from tearing down `g_cdc`.
- **Prevention:** Always stop `serial-getty@ttyGS0.service` before switching USB role from `device` to `host`.

## Reading debugfs or `/sys/bbd/*` on stock Android reboots the phone
- **Symptom:** The phone reboots instantly while capturing sensor hub or clock data in Lineage/Miku-Picked UI.
- **Cause:** Samsung's kernel has CFI; several debugfs nodes and the `bbd` sysfs files hit a CFI failure and panic.
- **Prevention:** On stock, never read debugfs and never read or write `/sys/bbd/*`. Capture scripts (`tools/capture-stock-sensorhub.sh`, `tools/fingerprint/pull-stock-tee.sh`) avoid both.

## Never unload the sensor hub driver
- **Symptom:** `rmmod broadcom_sensorhub` hangs the kernel.
- **Cause:** The driver's remove path hangs (Samsung's driver was never meant to be unloaded).
- **Prevention:** Restart `o1s-sensorhub.service` or reboot instead. The hub firmware must match the stock `lhd` runtime (CRC 220, length 387535).

## A Wayland-only Mesa sends X11 apps to software rendering
- **Symptom:** Steam, Luanti under XWayland and other X11 apps run at a few fps.
- **Cause:** The G78 Mesa in `/opt/mesa-g78` was built with `-Dplatforms=wayland -Dglx=disabled`, so XWayland clients fell back to llvmpipe.
- **Prevention:** Build with `-Dplatforms=x11,wayland -Dglx=dri` (`tools/add-mesa-g78.sh`, `tools/mesa-g78-x11.sh`).

## Peripheral clocks without a CMU driver
- **Symptom:** A peripheral's first register access hangs or raises an SError.
- **Cause:** Mainline has no Exynos 2100 CMU driver. Blocks behind a Q-channel in manual mode (ENABLE=0, CLOCK_REQ=0) stay clocked off; Samsung's CAL sets CLOCK_REQ before use.
- **Prevention:** Look up the block's `QCH_CON_*` register in the stock `cmucal-sfr.c` and set CLOCK_REQ early, as done for the audio and display SysMMUs and the vibrator PWM (`exynos-s2mpu.c`).

## Never write the USI2 `SW_CONF` register
- **Symptom:** The whole bus fabric hangs.
- **Cause:** USI2/SPI2 (the fingerprint sensor's bus) is secure-guarded by the TZASC (t2s finding).
- **Prevention:** Leave USI2 alone; fingerprint is blocked anyway (`docs/FINGERPRINT-NOTES.md`).

## Don't change the base root image while a tether overlay exists
- **Symptom:** The tethered root is corrupted.
- **Cause:** `artifacts/tether-overlay.qcow2` stores only the blocks changed on top of `rootfs-o1s.img`; changing the base under it breaks the overlay.
- **Prevention:** Change the running system through the phone (or QEMU with the overlay), and only read the base image (`debugfs`, `qemu-img convert -U`).
