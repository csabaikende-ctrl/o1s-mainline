# Firmware (SM-G991B / o1s)

> 🇧🇷 [Português](README.pt-BR.md)

No proprietary blobs are shipped in this repository. They come from your own
phone or your own copy of the stock vendor files. `tools/build-rootfs.sh` reads
them from `FW_DIR` (default:
`../sources/proprietary_vendor_samsung_o1s/proprietary/vendor/firmware`).

| Stock file(s) (`/vendor/firmware/`) | Needed for | Installed as (`/usr/lib/firmware/`) |
| --- | --- | --- |
| `bcmdhd_sta.bin_b1`, `bcmdhd_clm.blob`, `nvram.txt_CS01_semco_b1` | BCM4375B1 Wi-Fi | `brcm/brcmfmac43752-pcie.samsung,o1s.{bin,clm_blob,txt}` |
| `bcm4375B1_semco_sem.hcd` | BCM4375B1 Bluetooth | `brcm/BCM4375B1.hcd` (+ `BCM.hcd` links) |
| `y792_o1.bin` | SLSI touchscreen | `y792_o1.bin` |
| `calliope_sram.bin`, `calliope_dram.bin` | ABOX audio DSP | same names |

The sensor hub needs Samsung's `lhd` daemon and its Android libraries from the
stock vendor/system partitions (`lhd`, `linker64`, `lib64/*.so`, `lhd.conf`).
They're collected into `artifacts/android-lhd-root/` and installed to
`/opt/lhd-root` by `tools/sensorhub/install-sensorhub.sh`. The hub firmware
patch built into the kernel driver must match that `lhd` (CRC 220, length
387535).

Do not commit any firmware binaries, NVRAM files or Android libraries.
`.gitignore` excludes the firmware file types and the whole `artifacts/` folder.
