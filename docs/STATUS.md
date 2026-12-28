# Project Status

[Português](pt-BR/STATUS.md)

Mainline Linux 7.4 boots on the Samsung Galaxy S21 (`SM-G991B`, `o1s`) from the RECOVERY
partition (Volume Up + Power), so Android stays on `BOOT` and keeps working. The root filesystem
is either served by the PC over USB (tethered, `tools/tether-root.sh`) or a loop image on
Android's userdata (native, installed by the S21 Linux Helper app). The phone runs Arch Linux
ARM with the Denial Mobile shell.

## Tested on the phone
- Display at 120 Hz, touch, backlight
- GPU: Panfrost on the Mali-G78 with the G78-patched Mesa (OpenGL ES 3.1), for Wayland and X11 apps
- Vulkan (experimental): PanVK for Bifrost v9, per app with `panvk-run`
- CPU frequency scaling (`schedutil` through ACPM, `tools/test-dvfs.sh`)
- Wi-Fi and Bluetooth (per-phone Bluetooth address from the serial number)
- Xbox Wireless Controller (model 1708) over Bluetooth, rumble included, in Steam Big Picture:
  `tools/controller/install-hid-microsoft.sh` fixes its cut-off HID descriptor
- Speakers (both amps)
- Sensor hub: auto-rotate, auto-brightness, proximity
- Battery, charging, thermal throttling (`o1s-thermald`)
- Android apps and Google Play (Droidloom), Steam (native ARM64 client, Big Picture)
- Remote access: SSH over USB or Tailscale. wayvnc works only in the Phosh session; Denial lacks
  the virtual pointer protocol, so wayvnc exits at start there
- Reboot to Android from the app grid; download mode with `o1s-reboot download`
- Vibrator: MAX77705 haptic over the Exynos PWM (`VIBRATOR.md`)
- Windows games through Proton, DXVK and PanVK (experimental): Muck runs at 720p in exclusive
  fullscreen with `disable-gpu-skinning=1` in its `boot.config`

## Built, not tested on the phone
- Native install end to end on a ROM without metadata encryption (tested in an emulator and
  QEMU, see `USER-GUIDE.md`)
- Charging limit and camera probe scripts in `tools/charging/` and `tools/camera/`
- Fingerprint kernel side: qbt2000 and TEEGRIS `tzdev` build, nothing is installed (see Blockers)

## Not working yet
- Microphone (capture starves with `ERROR_OF_MIC`, also unsolved in the t2s port)
- Cameras
- Modem: calls, SMS, mobile data (`MODEM.md`)
- PanVK limits for games: no geometry shaders, wrong compute results (Unity GPU skinning, DXVK's
  fps counter), and 4 GB of GPU address space per app, so 1080p or windowed fullscreen in Muck
  runs out of GPU memory

## Blockers
- The stock Samsung EL2 hypervisor prevents KVM. Its early memory (`el2_earlymem`) is 20 MiB; Linux sees 6.9 GiB of the 8 GiB RAM.
- Fingerprint: on the same chip, the t2s project found file-based TEEGRIS TAs rejected by the
  EL3 ACSD check and the fingerprint SPI bus guarded by the TZASC (`FINGERPRINT-NOTES.md`).
- The native install needs a Miku-Picked UI build with `EXYNOS2100_METADATA_ENCRYPTION=false`
  (`ROM.md`). Switching between encrypted and unencrypted builds wipes data.

## Next steps
- Find why PanVK's shader compiler gets instructions it cannot translate (the DXVK games above).
- Boot the modem CP with `tools/modem/o1s-modemd.py`.
- Pull the stock TEE files read-only from Android (`tools/fingerprint/pull-stock-tee.sh`), for
  research only.
- Build the release image (`tools/make-release-image.sh`).

The records of the earlier 7.3 port, which booted from `BOOT` with GNOME, are in the git history
of this file.
