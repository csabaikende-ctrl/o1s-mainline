# Kernel tree changes (Linux 7.4)

> 🇧🇷 [Português](README.pt-BR.md)

The kernel used for the o1s builds is Linux v7.4 plus these patches. Apply them
in order on a clean `v7.4` checkout:

The easy way: from the repo root, run `tools/apply-kernel-patches.sh` on a
fresh `git clone --depth 1 --branch v7.4` of Linux in `linux/`. It needs no git
identity and recovers from a failed earlier try. By hand:

```bash
git checkout v7.4
git am --keep-cr 000*.patch   # --keep-cr: a few sensor hub headers have CRLF lines
git apply 9999-o1s-working-tree.patch
```

- `0001`..`0009`: the port as committed in the kernel tree. `0001` brings in the
  drivers, DTS and config from this repository's `kernel/` directory.
- `9999-o1s-working-tree.patch`: later, uncommitted work:
  - Samsung sensor hub (SSP/BBD) driver with the 7.4 fixes and the
    vdd_mcu_1p8 hold
  - qbt2000 fingerprint driver and tzdev (TEEGRIS), built out of tree only
  - MAX77705 haptic duty cap and the PERIC0 PWM clock fix (`exynos-s2mpu.c`)
  - the current DTS (vibrator and TEEGRIS nodes) for the in-tree copy; the
    build itself uses `kernel/dts/exynos2100-o1s.dts`
  - the remaining small fixes

The out-of-tree modules build with:

```bash
make ARCH=arm64 LLVM=1 M=drivers/fingerprint modules
make ARCH=arm64 LLVM=1 M=drivers/misc/tzdev modules
```
