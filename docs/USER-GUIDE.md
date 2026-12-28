# S21 Linux: user guide

[Português](pt-BR/USER-GUIDE.md)

Mainline Linux 7.4 with Arch Linux ARM on the Galaxy S21 (SM-G991B, `o1s`),
next to Android. This guide covers the current setup.

> Experimental. Only ever write the **recovery** partition (and, for the
> native install, files inside Android's `/data`). Never write `sboot`, `pit`,
> `modem`, `efs`, `sec_efs` or `cpefs`. Flash with
> [Brokkr](https://github.com/Gabriel2392/brokkr-flash), **AP slot only**.

## How it boots

Linux lives in the **recovery** slot. Android stays on `boot` and is untouched.

| You do | Phone starts |
| --- | --- |
| Power on normally | Android |
| Power on holding **Volume Up + Power** | Linux |
| In Android: helper app, **Quickboot to Linux** | Linux |
| In Linux: app **Reboot to Android** | Android |
| In Linux: a normal reboot | Linux again |
| In Linux: `systemctl reboot download` | Download mode (for Brokkr) |

Linux's root filesystem comes from one of two places:

- **Tethered:** from the PC over the USB cable (`tools/tether-root.sh`). No
  changes to Android. The PC must stay connected.
- **Native:** from `/data/o1s-linux/rootfs.img` on the phone itself. Needs a
  ROM built without metadata encryption (see below) and the helper app.

## What works

| Works | Notes |
| --- | --- |
| Display, touch, GPU (Mali-G78, OpenGL ES 3.1) | Panfrost with a G78-patched Mesa in `/opt/mesa-g78` |
| Vulkan 1.4 (experimental) | Per app: `panvk-run <app>` |
| Wi-Fi, Bluetooth | |
| Speakers | On by default; slight crackle left at some volumes. Off: `sudo systemctl disable --now t2s-audio` |
| Accelerometer (rotation), light sensor (auto brightness), proximity | Samsung sensor hub |
| Battery, charging, thermal throttling | Charger current limits: see open items |
| Denial Mobile shell, Phosh as fallback | |
| Android apps and Google Play | Droidloom |
| Steam (native ARM64 client) | Big Picture works; most Windows games won't (Vulkan is experimental) |
| Remote desktop | wayvnc, Phosh session only; its password is in `artifacts/vnc-password.txt` on the build PC. Tailscale needs your own login (`sudo tailscale up`) |
| Vibrator | `tools/haptics/test-vibrator.sh`, see [`VIBRATOR.md`](VIBRATOR.md) |

Not yet: microphone, cameras, modem (calls/SMS/mobile data), fingerprint.

## Tethered use (no changes to Android)

1. Flash the tethered kernel once: Brokkr, AP slot,
   `artifacts/odin/o1s-recovery-tethered.tar.md5`.
2. On the PC: `sudo tools/tether-root.sh` and leave it running.
3. Connect the cable, power the phone off, then hold **Volume Up + Power**.
4. SSH: `ssh -i ~/.ssh/o1s_phone user@10.21.0.2`.
5. To stop: power the phone off (or use **Reboot to Android**), then press
   Ctrl-C in the tether terminal.

On Windows, tethered boot runs straight from Windows with a recovery built after
the NCM gadget change: see [`WINDOWS.md`](WINDOWS.md). The older route, inside
WSL2 with usbipd-win, is in [`WSL.md`](WSL.md).

## Native install (Linux on the phone, no PC)

1. Build the ROM with `EXYNOS2100_METADATA_ENCRYPTION := false`
   (`universal2100-common`). Switching between encrypted and unencrypted
   builds needs **one** data wipe. Android keeps per-file encryption.
2. Flash the ROM, format data once.
3. Make the phone copy on the PC: `tools/merge-native-image.sh`. It takes the
   tethered phone's current state (root image + tether overlay), checks it and
   shrinks it to its data + 2 GB, so you don't copy empty space over USB. The
   result is `artifacts/native/rootfs.img` + `recovery-o1s-native.img`.
   `tools/setup.sh` does this by itself when you pick native. For another
   image: `IMG=artifacts/full/rootfs-o1s.img tools/merge-native-image.sh`
   (Windows: `o1s.ps1 merge-native artifacts/full/rootfs-o1s.img`).
4. Copy both files to the phone, with Android running and USB debugging on:
   `adb push artifacts/native/rootfs.img artifacts/native/recovery-o1s-native.img /sdcard/Download/`.
   While installing, the phone needs about twice the image size + 1 GB free:
   the app copies `rootfs.img` into its own folder. Delete the copies in
   Download afterwards.
5. In the **S21 Linux Helper** app:
   - **Install Linux**: pick `rootfs.img`, choose how much storage Linux gets
     and a PIN.
   - **Flash Linux kernel**: pick `recovery-o1s-native.img`. The app backs up
     your original recovery first and checks every write.
   - **Quickboot to Linux**.
6. **Restore original recovery** in the app puts the normal recovery back.
   **Remove Linux** deletes the image.

The helper works without root on Miku-Picked UI builds that include it;
on other ROMs it needs root (su). It refuses to run on any phone other than
the S21 (o1s).

### SSH into a native install

Native Linux brings up the same USB network as the tethered boot: the phone
is always `10.21.0.2`. Without `tether-root.sh` running, give the PC its
address by hand, once per plug-in:

1. Plug the phone in and find the new USB network interface (for example
   `enp0s20u2`; the name depends on the port): `ip -br link`
2. Keep NetworkManager off it: `sudo nmcli device set enp0s20u2 managed no`
3. Give the PC its address:
   `sudo ip addr add 10.21.0.1/24 dev enp0s20u2`, then
   `sudo ip link set enp0s20u2 up`
4. Log in: `ssh -i ~/.ssh/o1s_phone -o IdentitiesOnly=yes user@10.21.0.2`.
   The native image was made from your tethered one, so your key already works.
5. Finish the setup from the repository (SSH key, sensor hub, thermal, Wi-Fi,
   Bluetooth): `tools/setup.sh finish`

The address goes away when you unplug the phone or restart the PC. Once Wi-Fi
works, SSH over Wi-Fi or Tailscale works too. On Windows: see "Native install:
SSH from Windows" in `WINDOWS.md`.

## Everyday things

- **PIN / sudo:** the PIN you chose is also the sudo password.
- **Auto brightness:** the "Auto brightness" app in the app grid toggles it.
- **Vulkan app:** `panvk-run vkcube`.
- **Steam:** `tools/steam/install-steam.sh` from the PC (about 3-4 GB, 30-60
  minutes once). Then open "Steam" in the app grid.
- **Vulkan for x86 games (experimental, untested with a game):** x86 games run
  through Valve's FEX-Emu, and by default their Vulkan goes to the x86 Mesa in
  FEX's RootFS. With PanVK installed (`tools/build-panvk-v9.sh`), put
  `o1s-fex-vk %command%` into a game's launch options (Steam: game ->
  Properties -> Launch Options). FEX's Vulkan thunks then send the game's
  Vulkan calls to PanVK. 64-bit games only (FEX ships no 32-bit Vulkan thunk).
  On the phone, `o1s-fex-vk --check` shows what it found. If anything is
  missing it runs the game unchanged; `O1S_FEX_VK=0` turns it off.
- **Screen recording (from the PC):** `tools/phone-record.sh`.
- **Shell choice:** `echo phosh | sudo tee /etc/o1s-shell` (or `denial`,
  `auto`), then reboot. `o1s-shell-select.service` reads it once per boot
  and writes `/run/o1s-shell/<shell>`; if Denial fails to start, the phone
  falls back to Phosh for that boot.

## Getting back to stock

- Android is never touched by Linux: power on normally.
- Original recovery: helper app **Restore original recovery**, or flash
  `artifacts/odin/o1s-recovery-RESTORE-lineage.tar.md5` with Brokkr (AP slot).

## Sharing an image

`artifacts/native/rootfs.img` is **personal** (Wi-Fi passwords, SSH keys,
Tailscale login, accounts). For other people, build a clean copy with
`sudo tools/make-release-image.sh`. It removes all of that, asks each new
user for a PIN on first boot, and only finishes if its personal-data scan
passes. The image still contains Samsung firmware files and Google Play
parts; check whether you may redistribute them before publishing.

## Screenshots and demo

- `docs/screenshots/helper-*.png`: every screen of the helper app (taken on an
  Android emulator set up to look like a Miku-Picked UI S21).
- `docs/screenshots/linux-*.png`: the same root image booted in QEMU.
- `docs/demo/s21-linux-demo.mp4`: flash kernel, install Linux, Quickboot, then
  the boot in QEMU up to the Phosh lock screen.

## Open items

- Charger current limits: `tools/charging/` (read-only check first).
- Front camera bring-up: `tools/camera/run-cam-probe.sh` (read-only first).
- Native boot: never tested on the phone yet.
- Older installs: images built before the X11 Mesa, the boot shell race fix or the sensor
  hub reset and power fixes get them with `tools/mesa-g78-x11.sh`,
  `tools/shell-fix/install-shell-fix.sh` and `tools/sensorhub/install-sensorhub.sh`, then a
  reboot (the loaded hub driver is never unloaded).
- Fingerprint: kernel drivers build (qbt2000, tzdev), nothing installed. The t2s project
  found it blocked by EL3 firmware on the same chip; see `FINGERPRINT-NOTES.md`.
- Microphone: not working yet (capture starves, also unsolved in the t2s port).
