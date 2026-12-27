# Modem (Shannon CP) on the S21: port plan and hardware map

Status 2026-12-27: **research only. No modem code runs on the phone yet.**
Nothing here has been tested on hardware. The values below come from
Samsung's S21 kernel source (Lineage `android_kernel_samsung_exynos2100`:
`drivers/soc/samsung/cpif`, `drivers/soc/samsung/cal-if`, the o1s DTS
`arch/arm64/boot/dts/samsung/o1s/o1s_eur_openx_w01_r02.dts`).

## Which approach, and why

Three other ports were compared (2026-12-27):

| Port | Modem approach | Result there |
|---|---|---|
| [a22x-mainline](https://github.com/Dodaskot/a22x-mainline) (MediaTek) | own CCCI driver + MediaTek RIL protocol + own IMS | calls, SMS, data, VoLTE; different modem family, nothing to reuse but the ModemManager façade idea |
| [S10Plus_Linux](https://github.com/gangg111/S10Plus_Linux) (Exynos 9820) | mainline: stopped before the CP boots; Droidian: vendor kernel + Android RIL in Halium | no modem on mainline |
| [exynos8895-mainline](https://github.com/proshiv85-byte/exynos8895-mainline) (S8+) | **own mainline driver `samsung-shannon.c`** (vendor-compatible user ABI) + `shannond.py` + AT channel + ModemManager plugin | **CP boots on mainline, LTE data, AT, outgoing calls** |

The S8+ way is the one taken here: it is proven on mainline on a Shannon CP,
its user space never needs Android, and it never writes a partition (the
CP's NV is served from a working copy of EFS; real EFS stays read-only).
Its driver is GPL-2.0.

## S21 vs S8+: what carries over

Same: the secure monitor calls (`SMC 0x82000700` READ/WRITE_CTRL for
`CP_CTRL_S/NS`, `0x82001011` SSS clock on/off around the signature check),
the boot ioctls on `umts_boot0`, SIPC5 framing (`mif,ipc_version = 0x32`,
protocol SIPC), SBD rings in the IPC region (`mif,link_attrs = 0x7c9`, the
same value as the S10+), and **the channel numbers**: `umts_ipc0/1` 235/236,
`umts_rfs0` 245, `umts_csd` 1, `umts_router` (AT) 25, `umts_dm0` 28,
`rmnet0..7` 10..17, `umts_boot0` 215, `umts_ramdump0` 225.

Different (each needs its own code):

| | S8+ (Exynos 8895) | S21 (Exynos 2100, CP "s5123ap") |
|---|---|---|
| PMU base / CP regs | CP regs at 0x30.. | PMU **0x15860000**, CP regs at **0x39xx** (table below) |
| CP_CTRL over SMC | one read | two 16-bit reads (`READ_CTRL` part 0 and 1, result in bits 31:16, error in 15:0) |
| Mailbox | MCU_IPC 0x15b40000, one IRQ | **0x15940000** (0x200), 5 IRQ groups (SPI 11..15, groups 0..2 enabled), shared regs at +0x100 (10) |
| AP/CP status words | mailbox ISSR registers | **in shared memory** (`DRAM_V2`), relative to cmsg = IPC +0xc0: ap2cp_msg +0x0, cp2ap_msg +0x4, ap2cp_united_status +0x8, cp2ap_united_status +0xc, llc +0x10/+0x14, kernel time +0x38/+0x3c (so IPC +0xc0 … +0xfc) |
| Packet data DL | zerocopy ring | **pktproc v2** (desc mode 1, 1 queue, 36-bit addresses, dedicated BAAW opened by `SMC 0x82000700` mode 11 `CP_BOOT_EXT_BAAW`) |
| Secure boot call | mode, sizes | mode 0 is OR'ed with the CP base (`use_mem_map_on_cp = 1`) |
| Extra channels | – | `ipc_loopback0` 244 (after `umts_dm0`), `smd4` 33, `umts_ciq0` 26 (at the end): link IDs follow the DT order |
| Extra IRQs | – | `RESET_REQ` SPI 476, `CP_ACTIVE` SPI 477; `ap2cp_cfg_addr` 0x14020000 |

## Hardware map (from Samsung's source)

### CP power (`cal-if/exynos2100/pmucal_cp_exynos2100.h`, base 0x15860000)

`CP_CTRL_NS` 0x3910 and `CP_CTRL_S` 0x3914 are only reached through the
secure monitor; everything else is a plain PMU register.

- **init**: CP_CTRL_S |= bit 3 (SMC); SYSTEM_OUT 0x3C20 |= bit 9; wait
  VGPIO_TX_MONITOR 0x0A10 bit 29; delay 0x118 us; CP_OUT 0x3920 |= bit 22;
  CP_CONFIGURATION 0x3900 |= bit 0; wait CP_STATUS 0x3904 bit 0; wait CP_IN
  0x3924 bit 4
- **status**: CP_STATUS 0x3904 bit 0
- **reset assert**: CP_CONFIGURATION bit 0 = 0; wait CP_STATUS bit 0 = 0
- **reset release**: SYSTEM_OUT |= bit 9; wait VGPIO_TX_MONITOR bit 29;
  delay; CP_CTRL_NS |= bit 5, &= ~bit 4 (SMC); CP_CONFIGURATION |= bit 0;
  wait CP_STATUS bit 0; wait CP_IN bit 4; CP_INT_EN 0x3944 |= bit 3
- **dump PC no PG**: CP_OUT bit 16 (enable 1 / disable 0)

### Memory (already reserved `no-map` in our DTS)

- `cp_rmem` 0x8_8000_0000, 0xd80_0000: CP 0x0 (0xd00_0000), VSS
  +0xd00_0000 (0x80_0000)
- `cp_rmem1` 0x8_9000_0000, 0xa00_0000: IPC +0x0 (0x80_0000), PKTPROC
  +0x80_0000 (0x100_0000), PKTPROC_UL +0x180_0000 (0x100_0000), L2B
  +0x280_0000 (0x560_0000), BTL +0x7e0_0000 (0x200_0000)
- IPC region layout: magic +0x0, access +0x4, legacy FMT head/tail
  +0x10…+0x1c, legacy RAW head/tail +0x20…+0x2c; offset table +0x60
  (cmsg 0xc0), +0x64 (srinfo 0xf800), +0x68 (clock table 0x200), +0x6c
  (buffer descriptors 0x800), +0x70 (capability 0xa0); capabilities
  +0xa0…+0xac (AP ones are 0); cmsg +0xc0; clock table +0x200; SBD
  descriptors +0x800; srinfo +0xf800 (0x800); legacy FMT queues at +0x1000
  (0x1000 each), legacy RAW at +0x3000 (TX 0x1fd000, RX 0x200000)
- Before the CP boots: AP2CP_CFG (0x1402_0000) is written 1 and must read
  back 1; the offset table is written and the cmsg words and capabilities
  are cleared (vendor `init_control_messages`)
- Note: `cp_rmem` is also the carve-out the kexec payload uses. Booting the
  CP and kexec at the same time is not supported.
- pktproc: CP side base 0x5080_0000 (UL 0x5180_0000), info 0x100, desc
  0xfff00, buffers from +0x100000, max packet 0x800, NAPI

## Safety rules for this work

- Never write the `modem`, `modem_debug`, `efs`, `sec_efs`, `cpefs` or any
  calibration partition. The CP image is read from the modem partition;
  NV comes from a copy of `efs/nv_data.bin`, and writes go to the copy.
- First hardware step is read-only: map the PMU and mailbox, read
  CP_STATUS and CP_CTRL (via SMC READ), change nothing.
- The CP firmware is signed and checked by the secure world; it is never
  modified.
- No emergency calls are to be relied on, ever, with this stack.

## Plan

1. **Done (2026-12-27), compile-tested only.** `samsung-shannon.c` is
   ported to the S21 hardware layer: `kernel/drivers/shannon/samsung-shannon.c`,
   built as `samsung-shannon-e2100.ko` only with `O1S_MODEM=1`
   (`O1S_MODEM=1 tools/build.sh`), which also adds CONFIG_WWAN and the DT
   node (`#ifdef O1S_MODEM` in the DTS; the default DTB is unchanged).
   Compiles against 7.4 with W=1 and no warnings. It has never run on a
   phone.
   - Kept from the S8+ driver: its user-space interface (device names, boot
     ioctls, framing), the SBD rings (the S21 descriptor layout is
     identical), legacy queues, rmnet, the WWAN AT port.
   - New for the S21: the PMU sequences above; status words in the cmsg
     area; the offset table and AP2CP_CFG write; two carve-outs (images in
     `cp_rmem`, IPC in `cp_rmem1`); secure boot modes 0/1/2/7 with the
     signature retry loop and the PKTPROC BAAW call; IRQ_CP2AP_ACTIVE = 3;
     LCD status after boot; `ds_det` module parameter (default 1, dual
     SIM, as stock sets on this model); the separate VSS secure check
     (mode 12, `CONFIG_VERIFY_VSS`) that stock `cbd` uses; the S21 channel table (with `umts_cass` and `ipc_loopback0`;
     the Korea/US-only `smd4` and `umts_ciq0` are left out, as the vendor
     driver does on this model).
   - Not done: pktproc (mobile data needs it on the S21), LLC, crash dumps.
   - Probe makes no secure monitor call and does not power the CP; it reads
     the PMU and clears/unmasks the AP side of the mailbox.
2. **Partly done (2026-12-27)**, read-only over adb root on Lineage
   (`artifacts/modem-stock/`, not in git):
   - The modem image is the `radio` partition (70 MiB), not `modem`. Its
     table of contents has the S8+ format (32-byte entries: name, file
     offset, CP load address, size, CRC, index):

     | entry | file offset | CP address | size |
     |---|---|---|---|
     | TOC | 0x0 | 0x4000_8000 | 0x410 |
     | BOOT | 0x420 | 0x4000_0000 | 0x3b3c |
     | MAIN | 0x3f60 | 0x4001_0000 | 0x3cf_fd70 |
     | VSS | 0x3d0_3ce0 | 0x4d00_0000 | 0x55_0474 |
     | NV | (from efs) | 0x49a0_0000 | 0x10_0000 |
     | OFFSET | - | - | 0x8_0000 |
     | INFO | 0x425_4160 | 0x4000_9000 | 0x2dc |

     CP address 0x4000_0000 is the start of `cp_rmem`: VSS lands at
     +0xd00_0000, which matches the carve-out layout, and NV at +0x9a0_0000.
   - Stock `cbd` runs as root with `-t ss310 -P by-name/radio -bm -mm -B
     umts_boot0 -D umts_ramdump0 -n /mnt/vendor/efs`. It loads in stages,
     requests the secure check for BOOT/MAIN and then separately for VSS
     (mode 12), and reads `nv_data.bin` from efs.
   - Live state: mobile data runs through pktproc + DIT.
   - **CP boot sequence (2026-12-27)**, from a modem restart on Android:
     stock `cbd` and `cpif` log every step to the kernel log
     (`artifacts/modem-stock/<time>/cp-boot-sequence.txt`). An strace of
     `cbd` was not needed (and a run outside init gets EACCES on
     `/dev/umts_boot0` unless it has init's groups). In order:
     1. `IOCTL_POWER_RESET` (mailbox reset: INTMR0 = 0xfcf20000, i.e. CP2AP
        interrupts 0, 2, 3, 8, 9 unmasked), then `IOCTL_POWER_ON`.
     2. Secure mode 2 (re-init) with 0, 0; then the PKTPROC BAAW window
        0x8_9080_0000 + 0x100_0000. Stock waits up to 400 ms for the VSS
        (voice) firmware to stop first (`CONFIG_REINIT_VSS`).
     3. Load stages into `cp_rmem`: TOC (0x410) at +0x8000, BOOT at +0x0,
        MAIN at +0x1_0000, VSS at +0xd00_0000, NV (1 MiB from efs) at
        +0x9a0_0000.
     4. Secure checks: mode 7 (p2 = base + 0x8000, p3 = 0x410: the TOC),
        mode 12 (p2 = base + 0xd00_0000, p3 = 0x80_0000 << 32 | 0x55_0474:
        VSS), mode 0 | base (p2 = 0x3b3c, p3 = 0x3cf_fd70: BOOT + MAIN).
        All return 0.
     5. `IOCTL_START_CP_BOOTLOADER`: control messages initialised with
        ds_det 1 and hw_rev 0, boot magic written, AP2CP_CFG 0 -> 1, the CP
        watchdog interrupt (SPI 402) disabled, cp_status 1, then ap_status
        1 (ap_united_status 0x4000 -> 0x4022).
     6. Handshake on the boot channel: requests 0x900D and 0x9F00.
     7. `IOCTL_COMPLETE_NORMAL_BOOTUP`: INIT_START from the CP -> pktproc
        and SBD set up -> PIF_INIT_DONE; PHONE_START (cp_capability_0 = 1)
        -> INIT_END once `umts_ipc0` and `umts_rfs0` are open -> ONLINE.
     The driver's parameters match all of this: the secure-check arguments,
     ds_det 1, the CP2AP interrupt mask, and the SBD layout (10 rings: the
     rmnet channels get none, the two multipdp rings are channels 10/11;
     descriptors at the same offsets as stock, 2572 for the first ring
     descriptor and 3852 for the read/write pointers). For `shannond` this
     means: re-init before loading, load the TOC too, and request the
     three checks in this order.
   **Daemon written (2026-12-27):** `tools/modem/o1s-modemd.py` is our own
   boot daemon (the S8+ `shannond.py` has no license, so none of it is
   copied). It boots the CP in the order above, serves NV reads and writes
   from a working copy, and passes AT commands through a UNIX socket:
   - `o1s-modemd.py plan`: prints the radio TOC and the boot steps without
     touching anything.
   - `o1s-modemd.py prepare-nv`: copies `nv_data.bin` from efs, mounted
     read-only with `noload`. Refuses to overwrite an existing copy.
   - `o1s-modemd.py run`: boots the CP and serves RFS/AT. The radio
     partition is opened read-only.
   - `o1s-modemd.py at AT+CGMI`: sends one AT command to the running daemon.
   `tools/modem/test-o1s-modemd.py` runs the boot, RFS and AT code against
   a fake driver on a PC: the 15 boot calls match the stock kernel log
   exactly, and the image data lands at the right offsets. It has not run
   on the phone.
3. On the phone: probe read-only, then boot the CP with `o1s-modemd.py run`
   (AT and IPC only, no data). Build with `O1S_MODEM=1 tools/build.sh`.
4. pktproc v2 for mobile data, then the ModemManager plugin from the S8+
   port.
