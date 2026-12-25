# Miku-Picked UI (Android 16) changes for the helper

> 🇧🇷 [Português](pt-BR/ROM.md)

The ROM side of the S21 Linux Helper lives on `picked-16` branches of two
device tree forks:

| Repo path in the ROM tree | Branch |
|---|---|
| `device/samsung/o1s` | [csabaikende-ctrl/android_device_samsung_o1s @ picked-16](https://github.com/csabaikende-ctrl/android_device_samsung_o1s/tree/picked-16) |
| `device/samsung/universal2100-common` | [csabaikende-ctrl/android_device_samsung_universal2100-common @ picked-16](https://github.com/csabaikende-ctrl/android_device_samsung_universal2100-common/tree/picked-16) |

- **o1s:** adds `S21LinuxHelper`, its root-side service, init rc, privapp
  permissions, SELinux policy and `ro.o1s.linux_helper=1`.
- **universal2100-common:** adds `EXYNOS2100_METADATA_ENCRYPTION`. It defaults
  to `true`, which changes nothing. Build with
  `export EXYNOS2100_METADATA_ENCRYPTION=false` to drop the whole-disk
  metadata layer (per-file encryption stays), which Linux on userdata needs.
  Switching between the two needs a data format.

The app's sources are in `helper-app/`. `helper-app/sync-to-rom.sh` copies them
into a ROM tree.
