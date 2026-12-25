# Documentation Index

> 🇧🇷 [Português](pt-BR/INDEX.md)

- [`USER-GUIDE.md`](USER-GUIDE.md) — How to boot, install, use and remove Linux on the phone today (recovery slot, tethered and native, helper app).
- [`WSL.md`](WSL.md) — Using the tools from Windows: Brokkr, WSL2 builds and the tethered boot with usbipd-win (not tested yet).
- [`STATUS.md`](STATUS.md) — What works, what is built but untested, blockers and next steps; older 7.3 records as history.
- [`ARCHITECTURE.md`](ARCHITECTURE.md) — Boot flow (recovery slot, tethered and native roots), repository layout and key hardware facts.
- [`PITFALLS.md`](PITFALLS.md) — Hardware bring-up pitfalls, root causes and how to avoid them.
- [`ROM.md`](ROM.md) — Miku-Picked UI device tree branches for the helper app and the encryption switch.
- [`VIBRATOR.md`](VIBRATOR.md) — Vibrator: MAX77705 haptic over the Exynos PWM, testing and troubleshooting.
- [`FINGERPRINT-NOTES.md`](FINGERPRINT-NOTES.md) — Fingerprint: the EL3 blocker, and the qbt2000 and TEEGRIS tzdev ports (build only).
- [`UPSTREAM.md`](UPSTREAM.md) — Catalogue of the upstream `t2s-mainline-linux` work: per-subsystem design, caveats, binary payloads, and the porting plan.

Elsewhere in the repo:
- [`../firmware/README.md`](../firmware/README.md) — Firmware and stock runtime files the image needs (none committed).
- [`../mesa/README.md`](../mesa/README.md) — The Mali-G78 Mesa patch and how the image builds Mesa.
- [`../kernel/patches/o1s-7.4-tree/README.md`](../kernel/patches/o1s-7.4-tree/README.md) — How the kernel patches are applied.
