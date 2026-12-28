# Documentation Index

[Português](pt-BR/INDEX.md)

- [`USER-GUIDE.md`](USER-GUIDE.md): booting, installing, using and removing Linux on the phone (recovery slot, tethered and native, helper app).
- [`WSL.md`](WSL.md): building and running the tools from Windows in WSL2, with usbipd-win for the tethered boot.
- [`WINDOWS.md`](WINDOWS.md): the tethered boot and phone commands straight from Windows, without WSL.
- [`STATUS.md`](STATUS.md): what works, what is built but untested, blockers and next steps.
- [`ARCHITECTURE.md`](ARCHITECTURE.md): boot flow (recovery slot, tethered and native roots), repository layout and key hardware facts.
- [`PITFALLS.md`](PITFALLS.md): hardware bring-up pitfalls, their causes and how to avoid them.
- [`ROM.md`](ROM.md): the Miku-Picked UI device tree branches for the helper app and the encryption switch.
- [`VIBRATOR.md`](VIBRATOR.md): the MAX77705 haptic over the Exynos PWM, testing and troubleshooting.
- [`FINGERPRINT-NOTES.md`](FINGERPRINT-NOTES.md): the EL3 blocker, and the qbt2000 and TEEGRIS tzdev ports (build only).
- [`MODEM.md`](MODEM.md): the Shannon modem port plan and hardware map.
- [`UPSTREAM.md`](UPSTREAM.md): catalogue of the upstream `t2s-mainline-linux` work, per subsystem, with the porting plan.

Elsewhere in the repo:
- [`../firmware/README.md`](../firmware/README.md): firmware and stock runtime files the image needs (none committed).
- [`../mesa/README.md`](../mesa/README.md): the Mali-G78 Mesa patch and how the image builds Mesa.
- [`../kernel/patches/o1s-7.4-tree/README.md`](../kernel/patches/o1s-7.4-tree/README.md): how the kernel patches are applied.
- [`../CHANGELOG.md`](../CHANGELOG.md): changes.
