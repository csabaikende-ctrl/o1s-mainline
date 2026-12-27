#!/bin/bash
# Native host build script for Samsung Galaxy S21 (SM-G991B, "o1s") mainline Linux.
# Derived from jimmycarles9991-glitch/t2s-mainline-linux tools/build.sh.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
mkdir -p artifacts

STOCK=${STOCK:-$ROOT/reference/o1s-dump/boot-lineage.img}
OUT=${OUT:-artifacts/boot-o1s-mainline.img}
DTB=${DTB:-artifacts/exynos2100-o1s.dtb}
KERNEL_COMMIT="e767a4ea70a3992c37ed604157d32f0dfbf9b1e3"
# Userspace cross compiler for the initramfs /init (any aarch64-linux-gnu gcc).
CROSS_USER=${CROSS_USER:-aarch64-linux-gnu-}
# Kernel toolchain: KERNEL_LLVM=1 builds with clang/lld (no aarch64 gcc needed).
KERNEL_LLVM=${KERNEL_LLVM:-0}

[ -f "$STOCK" ] || { echo "ERROR: base boot image not found at $STOCK (set STOCK=...)"; exit 1; }
[ "$(grep -c 's21 probe stub' "$STOCK" || true)" = 0 ] || { echo "ERROR: $STOCK already contains the stub"; exit 1; }
# The boot init is freestanding C: a GNU cross gcc, or clang + lld.
if command -v "${CROSS_USER}gcc" >/dev/null; then
  INIT_CC=("${CROSS_USER}gcc" -fno-tree-loop-distribute-patterns); INIT_STRIP="${CROSS_USER}strip"
elif command -v clang >/dev/null && command -v ld.lld >/dev/null && command -v llvm-strip >/dev/null; then
  INIT_CC=(clang --target=aarch64-linux-gnu -fuse-ld=lld); INIT_STRIP=llvm-strip
else
  echo "ERROR: neither ${CROSS_USER}gcc nor clang/lld/llvm-strip found (set CROSS_USER=...)"; exit 1
fi
command -v dtc >/dev/null || { echo "ERROR: dtc not found"; exit 1; }
command -v python3 >/dev/null || { echo "ERROR: python3 not found"; exit 1; }

# 1. Disable boot-time userspace phy_full() in init.c (kernel t2s_usbphy.c owns it)
[ -f artifacts/init.c.orig ] || cp rootfs/init.c artifacts/init.c.orig
sed -i 's|^\tphy_full();$|\t/* v17: USB PHY is brought up by the kernel driver t2s_usbphy.c */|' rootfs/init.c

# 2. Build static init binary
echo "== Building initramfs /init"
# USB gadget: O1S_GADGET=ncm (default) sets up NCM + ACM through configfs in
# /init, which Windows 10 2004+/11 and Linux both drive with their own
# drivers. O1S_GADGET=cdc keeps the older built-in CDC ECM + ACM gadget,
# which Windows has no inbox driver for.
O1S_GADGET=${O1S_GADGET:-ncm}
# Modem: O1S_MODEM=1 builds the experimental Shannon CP driver as a module
# (samsung-shannon-e2100.ko) and adds its DT node. Off by default: normal
# kernels and DTBs are unchanged. See docs/MODEM.md.
O1S_MODEM=${O1S_MODEM:-0}
case "$O1S_MODEM" in 0|1) ;; *) echo "ERROR: O1S_MODEM must be 0 or 1"; exit 1 ;; esac
# Fingerprint: O1S_FINGERPRINT=1 adds the sensor and its LDO24 supply to the
# DTB (research only, see docs/FINGERPRINT-NOTES.md). The qbt2000-o1s and
# tzdev modules are built separately by tools/fingerprint/build-fp-modules.sh.
O1S_FINGERPRINT=${O1S_FINGERPRINT:-0}
case "$O1S_FINGERPRINT" in 0|1) ;; *) echo "ERROR: O1S_FINGERPRINT must be 0 or 1"; exit 1 ;; esac
case "$O1S_GADGET" in
  ncm) INIT_DEFS=() ;;
  cdc) INIT_DEFS=(-DO1S_LEGACY_GADGET) ;;
  *) echo "ERROR: O1S_GADGET must be ncm or cdc"; exit 1 ;;
esac
"${INIT_CC[@]}" "${INIT_DEFS[@]}" -static -nostdlib -ffreestanding -fno-builtin -fno-stack-protector \
  -O1 -Wall -Wl,--build-id=none \
  -o artifacts/init rootfs/init.c
"$INIT_STRIP" artifacts/init

# 3. Ensure arm64 static busybox exists in artifacts/busybox
if [ ! -f artifacts/busybox ]; then
  echo "ERROR: artifacts/busybox (aarch64 static) is missing."
  echo "Build it first with: tools/build-busybox.sh   (or put any static aarch64 busybox there)"
  exit 1
fi
chmod +x artifacts/busybox

# 4. Generate rootfs.sh (with current epoch) and initramfs.list (with absolute $ROOT)
sed "s/@EPOCH@/$(date +%s)/" rootfs/rootfs.sh.in > artifacts/rootfs.sh
sed "s|@ROOT@|$ROOT|g" rootfs/initramfs.list.in > artifacts/initramfs.list

# 5. Prepare t2s.fragment for host initramfs path
cp kernel/config/t2s.fragment artifacts/o1s-base.fragment
sed -i '/^CONFIG_USB_G_SERIAL=/d' artifacts/o1s-base.fragment
sed -i '/^CONFIG_INITRAMFS_SOURCE=/d' artifacts/o1s-base.fragment
for l in \
  'CONFIG_BLOCK=y' 'CONFIG_BLK_DEV=y' 'CONFIG_BLK_DEV_LOOP=y' 'CONFIG_PARTITION_ADVANCED=y' 'CONFIG_EFI_PARTITION=y' \
  'CONFIG_SCSI=y' 'CONFIG_SCSI_UFSHCD=y' 'CONFIG_SCSI_UFSHCD_PLATFORM=y' 'CONFIG_BLK_DEV_SD=y' \
  'CONFIG_EXT4_FS=y' 'CONFIG_F2FS_FS=y' 'CONFIG_BTRFS_FS=y' 'CONFIG_UNICODE=y' \
  'CONFIG_SECURITY=y' 'CONFIG_SECURITYFS=y' 'CONFIG_SECURITY_LANDLOCK=y' 'CONFIG_LSM="landlock"' \
  'CONFIG_COREDUMP=y' 'CONFIG_MAGIC_SYSRQ=y' 'CONFIG_HOTPLUG_CPU=y' 'CONFIG_PROC_PAGE_MONITOR=y' 'CONFIG_DEBUG_FS=y' \
  'CONFIG_BINFMT_ELF=y' 'CONFIG_PROC_FS=y' 'CONFIG_DEVMEM=y' 'CONFIG_STRICT_DEVMEM=n' \
  'CONFIG_SYSFS=y' 'CONFIG_DEVTMPFS=y' 'CONFIG_USB_SUPPORT=y' 'CONFIG_USB_GADGET=y' 'CONFIG_USB_DWC3=y' 'CONFIG_NET=y' 'CONFIG_NETDEVICES=y' 'CONFIG_INET=y' 'CONFIG_USB_CDC_COMPOSITE=y' 'CONFIG_U_SERIAL_CONSOLE=y' \
  'CONFIG_TMPFS=y' 'CONFIG_TMPFS_POSIX_ACL=y' 'CONFIG_TMPFS_XATTR=y' 'CONFIG_CGROUPS=y' 'CONFIG_MEMCG=y' 'CONFIG_CGROUP_SCHED=y' \
  'CONFIG_INOTIFY_USER=y' 'CONFIG_FANOTIFY=y' 'CONFIG_FHANDLE=y' 'CONFIG_EPOLL=y' 'CONFIG_SIGNALFD=y' 'CONFIG_TIMERFD=y' 'CONFIG_EVENTFD=y' \
  'CONFIG_FUTEX=y' 'CONFIG_POSIX_TIMERS=y' 'CONFIG_SHMEM=y' 'CONFIG_MULTIUSER=y' 'CONFIG_FILE_LOCKING=y' 'CONFIG_ADVISE_SYSCALLS=y' \
  'CONFIG_UNIX=y' 'CONFIG_UNIX98_PTYS=y' 'CONFIG_SYSCTL=y' 'CONFIG_PROC_SYSCTL=y' 'CONFIG_BINFMT_SCRIPT=y' 'CONFIG_AUTOFS_FS=y' \
  'CONFIG_NAMESPACES=y' 'CONFIG_UTS_NS=y' 'CONFIG_IPC_NS=y' 'CONFIG_PID_NS=y' 'CONFIG_NET_NS=y' 'CONFIG_SECCOMP=y' 'CONFIG_SECCOMP_FILTER=y' \
  'CONFIG_PACKET=y' 'CONFIG_IPV6=y' 'CONFIG_TTY=y' 'CONFIG_PRINTK_TIME=y' \
  'CONFIG_INITRAMFS_COMPRESSION_NONE=y'; do
  k=${l%%=*}; grep -q "^$k=" artifacts/o1s-base.fragment || echo "$l" >> artifacts/o1s-base.fragment
done
echo "CONFIG_INITRAMFS_SOURCE=\"$ROOT/artifacts/initramfs.list\"" >> artifacts/o1s-base.fragment
if [ "$O1S_GADGET" = ncm ]; then
  # The built-in legacy gadget would claim the UDC before /init can.
  sed -i '/^CONFIG_USB_CDC_COMPOSITE=/d' artifacts/o1s-base.fragment
  printf '%s\n' '# CONFIG_USB_CDC_COMPOSITE is not set' 'CONFIG_USB_CONFIGFS=y' \
    'CONFIG_USB_CONFIGFS_NCM=y' 'CONFIG_USB_CONFIGFS_ACM=y' >> artifacts/o1s-base.fragment
fi
if [ "$O1S_MODEM" = 1 ]; then
  printf '%s\n' 'CONFIG_WWAN=y' 'CONFIG_SAMSUNG_SHANNON_E2100=m' >> artifacts/o1s-base.fragment
fi

# 6. Verify linux/ source tree exists
if [ ! -d "$ROOT/linux" ]; then
  echo "ERROR: $ROOT/linux not found. Clone the pinned mainline commit first:"
  echo "  git clone --depth 1 --revision $KERNEL_COMMIT https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git linux"
  exit 1
fi

cd "$ROOT/linux"

# 7. Apply patches idempotently
echo "== Applying kernel patches"
# Trees rebased with the port already committed (o1s-7.4 branch) skip this.
PATCHES=(../kernel/patches/*.patch)
git log -1 --format=%s --grep="port from o1s-mainline" 2>/dev/null | grep -q . && { echo "  port already committed in linux/, skipping patches"; PATCHES=(); }
for p in "${PATCHES[@]}"; do
  if patch -p1 -N --dry-run -s < "$p" >/dev/null 2>&1; then
    patch -p1 -N -s < "$p" && echo "  applied $(basename "$p")"
  else
    echo "  skipped (already applied or conflicts): $(basename "$p")"
  fi
done
# Hard asserts for the audio codec patches: the loop above silently skips
# conflicts, which would otherwise ship muted amps unnoticed (#11).
grep -q SNDRV_PCM_FMTBIT_S32_LE sound/soc/codecs/cs35l41.h || { echo "FATAL: 0006 cs35l41 S32_LE patch not applied"; exit 1; }
grep -q 'min(asp_wl, 24U)' sound/soc/codecs/cs35l41.c || { echo "FATAL: 0007 cs35l41 RXWL clamp not applied"; exit 1; }

# 8. Copy custom drivers into linux/
echo "== Copying custom drivers"
cp ../kernel/drivers/acpm-pmic/t2s_fmp.c drivers/firmware/t2s_fmp.c
# The ABOX debug helpers (t2s_aboxfw*, /proc triggers only) embed the audio DSP
# firmware. It is Samsung's and not shipped: without it, build without them.
if [ -f ../firmware/calliope_sram.bin ] && [ -f ../firmware/calliope_dram.bin ]; then
  cp ../firmware/calliope_sram.bin ../firmware/calliope_dram.bin drivers/firmware/
else
  echo "   note: firmware/calliope_*.bin not found - building without the ABOX debug helpers (audio itself is unaffected)"
  sed -i '/^obj-y += t2s_aboxfw2\?\.o$/d' drivers/firmware/Makefile
fi
cp ../kernel/drivers/ufs/ufs-e2100-drv.c drivers/ufs/host/ufs-e2100-drv.c
cp ../kernel/drivers/usb-phy/t2s_usbphy.c drivers/phy/t2s_usbphy.c
cp ../kernel/drivers/acpm-pmic/t2s_acpm_peek.c drivers/firmware/t2s_acpm_peek.c
sed -i '/t2s_audprobe/d' drivers/firmware/Makefile; rm -f drivers/firmware/t2s_audprobe.c
cp ../kernel/drivers/acpm-pmic/t2s_acpm_rtc.c drivers/firmware/t2s_acpm_rtc.c
cp ../kernel/drivers/acpm-pmic/t2s_poweroff.c drivers/firmware/t2s_poweroff.c
cp ../kernel/drivers/acpm-pmic/t2s_s2mps23_keys.c drivers/firmware/t2s_s2mps23_keys.c
cp ../kernel/drivers/acpm-pmic/t2s_s2mps23_ldo25.c drivers/regulator/t2s_s2mps23_ldo25.c
cp ../kernel/drivers/display-backlight/t2s_s6e3fab_bl.c drivers/video/backlight/t2s_s6e3fab_bl.c
cp ../kernel/drivers/regulator-s2dos05/t2s_s2dos05.c drivers/regulator/t2s_s2dos05.c
cp ../kernel/drivers/s2mpb02-flash/t2s_s2mpb02_torch.c drivers/leds/t2s_s2mpb02_torch.c
cp ../kernel/drivers/dp-out/t2s_dp_probe.c drivers/gpu/drm/t2s_dp_probe.c
cp ../kernel/drivers/cpufreq/t2s_acpm_cpufreq.c drivers/cpufreq/t2s_acpm_cpufreq.c
# The copy above runs after patch application and must win over the stale
# step-worker cpufreq hunk still embedded in 0100 (see docs/UPSTREAM.md 3.12).
grep -q T2S_SETTLE_US drivers/cpufreq/t2s_acpm_cpufreq.c || { echo "FATAL: cpufreq v4 driver not installed (settle discipline missing)"; exit 1; }
if grep -q want_khz drivers/cpufreq/t2s_acpm_cpufreq.c; then echo "FATAL: stale step-worker cpufreq driver installed"; exit 1; fi
cp ../kernel/drivers/clk/clk-t2s-acpm-gpu.c drivers/clk/clk-t2s-acpm-gpu.c
cp ../kernel/drivers/abox2100/exynos2100_abox_rproc.c drivers/remoteproc/exynos2100_abox_rproc.c
cp ../kernel/drivers/abox2100/exynos2100_abox.h include/linux/remoteproc/exynos2100_abox.h
cp ../kernel/drivers/abox2100/exynos2100-abox2-core.c sound/soc/samsung/exynos2100-abox2-core.c
cp ../kernel/drivers/abox2100/exynos2100-abox2-pcm.c sound/soc/samsung/exynos2100-abox2-pcm.c
cp ../kernel/drivers/abox2100/exynos2100-abox2-uaif.c sound/soc/samsung/exynos2100-abox2-uaif.c
cp ../kernel/drivers/abox2100/exynos2100-abox2.h sound/soc/samsung/exynos2100-abox2.h
cp ../kernel/drivers/abox2100/exynos2100-abox2-reg.h sound/soc/samsung/exynos2100-abox2-reg.h
cp ../kernel/drivers/sound/exynos2100-vts-slif.c sound/soc/samsung/exynos2100-vts-slif.c
cp ../kernel/drivers/sound/t2s-audio-machine.c sound/soc/samsung/t2s-audio-machine.c
cp ../kernel/drivers/max77705-muic/t2s_max77705_muic.c drivers/soc/samsung/t2s_max77705_muic.c
cp ../kernel/drivers/shannon/samsung-shannon.c drivers/misc/samsung-shannon-e2100.c

grep -q T2S_CS40L2X drivers/input/misc/Kconfig || printf 'config T2S_CS40L2X\n\tbool "t2s cs40l2x deps"\n\tselect FW_LOADER\n\tselect FW_CS_DSP\n' >> drivers/input/misc/Kconfig
sed -i '/^obj-y += cs40l2x_s1\.o$/d' drivers/input/misc/Makefile
grep -q t2s_s2dos05 drivers/regulator/Makefile || echo "obj-y += t2s_s2dos05.o" >> drivers/regulator/Makefile
grep -q t2s_acpm_rtc drivers/firmware/Makefile || echo "obj-y += t2s_acpm_rtc.o" >> drivers/firmware/Makefile
grep -q t2s_poweroff drivers/firmware/Makefile || echo "obj-y += t2s_poweroff.o" >> drivers/firmware/Makefile
grep -q t2s_s2mps23_keys drivers/firmware/Makefile || echo "obj-y += t2s_s2mps23_keys.o" >> drivers/firmware/Makefile
grep -q t2s_s2mps23_ldo25 drivers/regulator/Makefile || echo "obj-y += t2s_s2mps23_ldo25.o" >> drivers/regulator/Makefile
grep -q t2s_s6e3fab_bl drivers/video/backlight/Makefile || echo "obj-y += t2s_s6e3fab_bl.o" >> drivers/video/backlight/Makefile
grep -q t2s_s2mpb02_torch drivers/leds/Makefile || echo "obj-y += t2s_s2mpb02_torch.o" >> drivers/leds/Makefile
grep -q t2s_dp_probe drivers/gpu/drm/Makefile || echo "obj-y += t2s_dp_probe.o" >> drivers/gpu/drm/Makefile
grep -q t2s_acpm_cpufreq drivers/cpufreq/Makefile || echo 'obj-m += t2s_acpm_cpufreq.o' >> drivers/cpufreq/Makefile
grep -q SAMSUNG_SHANNON_E2100 drivers/misc/Kconfig || printf 'config SAMSUNG_SHANNON_E2100\n\ttristate "Samsung Shannon modem on Exynos 2100 (shared memory, experimental)"\n\tdepends on ARCH_EXYNOS || COMPILE_TEST\n\tdepends on ARM64 && NET && OF && WWAN\n\tselect MFD_SYSCON\n\thelp\n\t  CP power control, firmware loading and IPC channels of the\n\t  Galaxy S21 (o1s) modem. Ported from the Exynos 8895 driver.\n' >> drivers/misc/Kconfig
grep -q samsung-shannon-e2100 drivers/misc/Makefile || echo 'obj-$(CONFIG_SAMSUNG_SHANNON_E2100) += samsung-shannon-e2100.o' >> drivers/misc/Makefile
grep -q t2s_max77705_muic drivers/soc/samsung/Makefile || echo "obj-y += t2s_max77705_muic.o" >> drivers/soc/samsung/Makefile
grep -q t2s_acpm_peek drivers/firmware/Makefile || echo "obj-y += t2s_acpm_peek.o" >> drivers/firmware/Makefile
grep -q t2s_usbphy drivers/phy/Makefile || echo 'obj-$(CONFIG_GENERIC_PHY) += t2s_usbphy.o' >> drivers/phy/Makefile
grep -q t2s_fmp drivers/firmware/Makefile || echo "obj-y += t2s_fmp.o" >> drivers/firmware/Makefile
grep -q CLK_T2S_ACPM_GPU drivers/clk/Kconfig || printf 'config CLK_T2S_ACPM_GPU\n\ttristate "Exynos2100 GPU clock via ACPM DVFS (t2s)"\n\tdepends on COMMON_CLK\n' >> drivers/clk/Kconfig
grep -q clk-t2s-acpm-gpu drivers/clk/Makefile || echo 'obj-$(CONFIG_CLK_T2S_ACPM_GPU) += clk-t2s-acpm-gpu.o' >> drivers/clk/Makefile
grep -q EXYNOS2100_VTS_SLIF sound/soc/samsung/Kconfig || printf 'config SND_SOC_SAMSUNG_EXYNOS2100_VTS_SLIF\n\ttristate "Samsung Exynos2100 VTS serial LIF (DMIC to ABOX)"\n\tdepends on SND_SOC_SAMSUNG\n' >> sound/soc/samsung/Kconfig
grep -q exynos2100-vts-slif sound/soc/samsung/Makefile || echo 'obj-$(CONFIG_SND_SOC_SAMSUNG_EXYNOS2100_VTS_SLIF) += exynos2100-vts-slif.o' >> sound/soc/samsung/Makefile
grep -q SND_SOC_SAMSUNG_T2S_AUDIO sound/soc/samsung/Kconfig || printf 'config SND_SOC_SAMSUNG_T2S_AUDIO\n\ttristate "Samsung Galaxy S21+ sound card (t2s-audio)"\n\tdepends on SND_SOC_SAMSUNG\n' >> sound/soc/samsung/Kconfig
grep -q t2s-audio-machine sound/soc/samsung/Makefile || echo 'obj-$(CONFIG_SND_SOC_SAMSUNG_T2S_AUDIO) += t2s-audio-machine.o' >> sound/soc/samsung/Makefile

# 9. Configure kernel
echo "== Configuring kernel"
if [ "$KERNEL_LLVM" = 1 ]; then M=(make ARCH=arm64 LLVM=1); else M=(make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-); fi
"${M[@]}" tinyconfig
scripts/kconfig/merge_config.sh -m .config \
  ../artifacts/o1s-base.fragment \
  ../kernel/config/t2s-v13.fragment \
  ../kernel/config/t2s-v17.fragment \
  ../kernel/config/t2s-v19.fragment \
  ../kernel/config/t2s-v20.fragment \
  ../kernel/config/t2s-v22.fragment \
  ../kernel/config/t2s-v21.fragment \
  ../kernel/config/t2s-v23.fragment \
  ../kernel/config/t2s-v24.fragment \
  ../kernel/config/t2s-v25.fragment \
  ../kernel/config/t2s-v26.fragment \
  ../kernel/config/t2s-v27.fragment \
  ../kernel/config/t2s-bt.fragment \
  ../kernel/config/t2s-v29.fragment \
  ../kernel/config/t2s-v30.fragment \
  ../kernel/config/t2s-usbhost.fragment \
  ../kernel/config/t2s-bthid.fragment \
  ../kernel/config/t2s-kexec.fragment \
  ../kernel/config/t2s-scanout.fragment \
  ../kernel/config/t2s-haptics.fragment \
  ../kernel/config/t2s-gyro.fragment \
  ../kernel/config/t2s-v88.fragment \
  ../kernel/config/t2s-dp.fragment \
  ../kernel/config/t2s-nfc.fragment \
  ../kernel/config/t2s-thermal.fragment \
  ../kernel/config/t2s-perf.fragment \
  ../kernel/config/t2s-dvfs.fragment \
  ../kernel/config/t2s-abox2100.fragment \
  ../kernel/config/o1s-phosh.fragment \
  ../kernel/config/o1s-rebootmode.fragment \
  ../kernel/config/o1s-haptics.fragment \
  ../kernel/config/o1s-gaming.fragment
# The fragments build the ABOX DSP firmware into the kernel from ../firmware.
# It is Samsung's and not shipped: without all four files, leave it out of the
# kernel; the ABOX module then loads it from the root image's /usr/lib/firmware
# (tools/build-rootfs.sh installs it from FW_DIR).
CALLIOPE_OK=1
for f in calliope_sram.bin calliope_dram.bin calliope_sram_2.bin calliope_dram_2.bin; do
  [ -s "../firmware/$f" ] || CALLIOPE_OK=0
done
if [ "$CALLIOPE_OK" = 0 ]; then
  echo "   note: firmware/calliope_*.bin incomplete - not building the audio DSP firmware into the kernel"
  scripts/config --file .config --set-str EXTRA_FIRMWARE ""
fi
"${M[@]}" olddefconfig

if [ "$O1S_MODEM" = 1 ]; then
  grep -q '^CONFIG_SAMSUNG_SHANNON_E2100=m' .config || { echo "ERROR: O1S_MODEM=1 but the Shannon driver is not enabled as a module"; exit 1; }
fi

if [ "$O1S_GADGET" = ncm ]; then
  for k in USB_CONFIGFS USB_CONFIGFS_NCM USB_CONFIGFS_ACM; do
    grep -qE "^CONFIG_${k}=y" .config || { echo "FATAL: CONFIG_${k} not enabled (O1S_GADGET=ncm)"; exit 1; }
  done
  ! grep -qE "^CONFIG_USB_CDC_COMPOSITE=y" .config || { echo "FATAL: CONFIG_USB_CDC_COMPOSITE still on with O1S_GADGET=ncm"; exit 1; }
fi
for k in RUST ANDROID_BINDER_IPC_RUST; do
  grep -qE "^CONFIG_${k}=y" .config || { echo "FATAL: CONFIG_${k} not enabled (Droidloom needs Rust Binder: install rust rust-src rust-bindgen, build with KERNEL_LLVM=1; see make rustavailable)"; exit 1; }
done
for k in DRM DRM_PANFROST DRM_EXYNOS2100_SCANOUT DRM_UDL EXYNOS_IOMMU; do
  grep -qE "^CONFIG_${k}=y" .config || { echo "FATAL: CONFIG_${k} not enabled"; exit 1; }
done
for k in CPU_FREQ CPU_FREQ_GOV_SCHEDUTIL CPU_FREQ_DEFAULT_GOV_SCHEDUTIL CPU_FREQ_GOV_USERSPACE CPU_FREQ_GOV_ONDEMAND MODULES MODULE_UNLOAD; do
  grep -qE "^CONFIG_${k}=y" .config || { echo "FATAL: CONFIG_${k} not enabled"; exit 1; }
done
grep -qE "^CONFIG_CLK_T2S_ACPM_GPU=[ym]$" .config || { echo "FATAL: CONFIG_CLK_T2S_ACPM_GPU not enabled"; exit 1; }
grep -qE "^CONFIG_DEVFREQ_GOV_USERSPACE=y" .config || { echo "FATAL: CONFIG_DEVFREQ_GOV_USERSPACE not enabled"; exit 1; }
grep -qE "^CONFIG_REMOTEPROC=y" .config || { echo "FATAL: CONFIG_REMOTEPROC not enabled"; exit 1; }
for k in EXYNOS2100_ABOX_REMOTEPROC SND_SOC_EXYNOS2100_ABOX2 SND_SOC_SAMSUNG_EXYNOS2100_VTS_SLIF SND_SOC_SAMSUNG_T2S_AUDIO; do
  grep -qE "^CONFIG_${k}=m$" .config || { echo "FATAL: CONFIG_${k} not a module"; exit 1; }
done
if grep -qE "^CONFIG_SND_SOC_SAMSUNG_ABOX=[ym]$" .config; then echo "FATAL: vendor ABOX still enabled (stage 0 of #11)"; exit 1; fi
if grep -qE "^CONFIG_SND_SOC_EXYNOS2100_MADERA=[ym]$" .config; then echo "FATAL: vendor Madera still enabled (stage 0 of #11)"; exit 1; fi

# 10. Compile Image, modules, and o1s DTB
echo "== Building Image ($(nproc) jobs)"
export KBUILD_MODPOST_WARN=1
"${M[@]}" -j"$(nproc)" Image
cp arch/arm64/boot/Image ../artifacts/Image.tmp
mv -f ../artifacts/Image.tmp ../artifacts/Image

"${M[@]}" -j"$(nproc)" modules
[ -f drivers/cpufreq/t2s_acpm_cpufreq.ko ] && cp drivers/cpufreq/t2s_acpm_cpufreq.ko ../artifacts/
[ -f drivers/clk/clk-t2s-acpm-gpu.ko ] && cp drivers/clk/clk-t2s-acpm-gpu.ko ../artifacts/
[ -f drivers/remoteproc/exynos2100_abox_rproc.ko ] && cp drivers/remoteproc/exynos2100_abox_rproc.ko ../artifacts/
[ -f sound/soc/samsung/snd-soc-exynos2100-abox2.ko ] && cp sound/soc/samsung/snd-soc-exynos2100-abox2.ko ../artifacts/
[ -f sound/soc/samsung/exynos2100-vts-slif.ko ] && cp sound/soc/samsung/exynos2100-vts-slif.ko ../artifacts/
[ -f sound/soc/samsung/t2s-audio-machine.ko ] && cp sound/soc/samsung/t2s-audio-machine.ko ../artifacts/

# Stage the modules for build-rootfs.sh / sync-overlay-modules.sh.
echo "== Staging modules (artifacts/modroot)"
rm -rf -- ../artifacts/modroot
"${M[@]}" INSTALL_MOD_PATH=../artifacts/modroot INSTALL_MOD_STRIP=1 modules_install >/dev/null

echo "== Building DTB ($DTB)"
DTS_DEFS=(); [ "$O1S_MODEM" = 1 ] && DTS_DEFS+=(-DO1S_MODEM)
[ "$O1S_FINGERPRINT" = 1 ] && DTS_DEFS+=(-DO1S_FINGERPRINT)
gcc -E -nostdinc -undef -x assembler-with-cpp "${DTS_DEFS[@]}" -I include -I scripts/dtc/include-prefixes \
  ../kernel/dts/exynos2100-o1s.dts | dtc -I dts -O dtb -o "../$DTB" -

cd "$ROOT"

# 11. Sanity checks
grep -aq 'samsung,o1s' "$DTB" || { echo "FATAL: samsung,o1s missing from $DTB"; exit 1; }
grep -aq 'y792_o1.bin' "$DTB" || { echo "FATAL: y792_o1.bin missing from $DTB"; exit 1; }
grep -aq 't2s,s6e3fab-backlight' "$DTB" || { echo "FATAL: s6e3fab-backlight missing from $DTB"; exit 1; }
grep -aq 'snps,quirk-frame-length-adjustment' "$DTB" || { echo "FATAL: DWC3 frame-length quirk missing from $DTB"; exit 1; }
grep -aq 'PSCI CPU_OFF returned' artifacts/Image || { echo "FATAL: cpu_die() park patch missing"; exit 1; }

# 12. Pack boot image with s21stub
[ -f bootloader/stub.bin ] || bootloader/build.sh
python3 bootloader/pack.py "$STOCK" "$OUT" --image artifacts/Image --dtb "$DTB" --delay-ms 3000

sha256sum artifacts/Image "$DTB" "$OUT"
ls -lh "$STOCK" "$OUT"
echo "== SUCCESS: built $OUT"
