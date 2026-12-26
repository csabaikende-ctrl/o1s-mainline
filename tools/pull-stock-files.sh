#!/bin/bash
# pull-stock-files.sh - copy everything the build needs from your own phone
# while it runs stock Lineage (USB debugging on, "rooted debugging" allowed):
#
#   reference/boot-lineage.img       BOOT partition     (STOCK for build.sh)
#   reference/recovery-lineage.img   RECOVERY partition (BASE for build-recovery.sh,
#                                    and the image to flash back to undo)
#   artifacts/stock-firmware/        Wi-Fi, Bluetooth, touch, audio DSP firmware
#                                    (FW_DIR for build-rootfs.sh)
#   artifacts/android-lhd-root/      Samsung's lhd sensor hub daemon and its
#                                    libraries, plus the Linux shim (sensor hub)
#
# Read-only on the phone. The only block devices read are BOOT and RECOVERY;
# efs, sec_efs, cpefs, persist, modem and every other partition are never
# opened. Files that already exist here are kept unless FORCE=1.
#
# Usage: tools/pull-stock-files.sh [all|images|firmware|lhd]   (default: all)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
WHAT=${1:-all}
FORCE=${FORCE:-0}
fail() { echo "pull-stock-files: $*" >&2; exit 1; }
case "$WHAT" in all|images|firmware|lhd) ;; *) fail "usage: $0 [all|images|firmware|lhd]";; esac
# ADB=adb.exe uses Windows' adb from inside WSL (the phone is on Windows' USB).
ADB=${ADB:-adb}
command -v "$ADB" >/dev/null || fail "$ADB missing (Arch: pacman -S android-tools)"
adb() { "$ADB" "$@"; }
# Copy one phone file with exec-out (works for adb.exe too, whose "pull" would
# need a Windows path), then check the size against the phone's.
getf() { # getf <phone-path> <local-file>
  local want got
  adb exec-out "cat '$1'" > "$2.part" || { rm -f "$2.part"; return 1; }
  want=$(adb shell "stat -c %s '$1'" | tr -d '\r')
  got=$(stat -c %s "$2.part")
  [ -n "$want" ] && [ "$want" = "$got" ] || { rm -f "$2.part"; return 1; }
  mv "$2.part" "$2"
}

echo "== waiting for the phone (Lineage, USB debugging on)"
adb wait-for-device
adb root >/dev/null 2>&1 || true
sleep 2
adb wait-for-device
[ "$(adb shell id -u | tr -d '\r')" = 0 ] \
  || fail "adb is not root: in Lineage turn on Settings > System > Developer options > Rooted debugging"
DEV=$(adb shell getprop ro.product.device | tr -d '\r')
case "$DEV" in o1s|o1sxxx|*o1s*) ;; *) fail "this is not a Galaxy S21 (o1s): ro.product.device=$DEV";; esac

# Read one whole partition (boot or recovery only) into a file, then check
# the copy against the phone's own SHA-256.
pull_part() { # pull_part <name> <out>
  local name=$1 out=$2 tmp
  case "$name" in boot|recovery) ;; *) fail "refusing to read partition $name";; esac
  if [ -s "$out" ] && [ "$FORCE" != 1 ]; then echo "  keep $out (FORCE=1 to replace)"; return; fi
  mkdir -p "$(dirname "$out")"
  tmp="$out.part"
  adb exec-out "dd if=/dev/block/by-name/$name bs=1M 2>/dev/null" > "$tmp"
  local want got
  want=$(adb shell "sha256sum /dev/block/by-name/$name" | tr -d '\r' | awk '{print $1}')
  got=$(sha256sum "$tmp" | awk '{print $1}')
  [ -n "$want" ] && [ "$want" = "$got" ] || { rm -f "$tmp"; fail "$name copy does not match the phone (try again)"; }
  mv "$tmp" "$out"
  echo "  $name -> $out ($(du -h "$out" | cut -f1), sha256 ok)"
}

if [ "$WHAT" = all ] || [ "$WHAT" = images ]; then
  echo "== boot and recovery partitions"
  pull_part boot "$ROOT/reference/boot-lineage.img"
  pull_part recovery "$ROOT/reference/recovery-lineage.img"
fi

if [ "$WHAT" = all ] || [ "$WHAT" = firmware ]; then
  echo "== firmware"
  FW="$ROOT/artifacts/stock-firmware"
  mkdir -p "$FW"
  for f in bcmdhd_sta.bin_b1 bcmdhd_clm.blob nvram.txt_CS01_semco_b1 bcm4375B1_semco_sem.hcd \
           y792_o1.bin calliope_sram.bin calliope_dram.bin calliope_sram_2.bin calliope_dram_2.bin; do
    if [ -s "$FW/$f" ] && [ "$FORCE" != 1 ]; then continue; fi
    getf "/vendor/firmware/$f" "$FW/$f" || fail "could not pull /vendor/firmware/$f"
  done
  echo "  $(ls "$FW" | wc -l) files in $FW"
fi

if [ "$WHAT" = all ] || [ "$WHAT" = lhd ]; then
  echo "== sensor hub runtime (lhd)"
  L="$ROOT/artifacts/android-lhd-root"
  if [ -s "$L/bin/lhd" ] && [ -s "$L/lib64/lhd_shim.so" ] && [ "$FORCE" != 1 ]; then
    echo "  keep $L (FORCE=1 to replace)"
  else
    rm -rf "$L.new"; mkdir -p "$L.new/bin" "$L.new/lib64" "$L.new/etc"
    first() { adb shell "for p in $*; do [ -f \"\$p\" ] && { echo \"\$p\"; break; }; done" | tr -d '\r'; }
    LHD=$(first /vendor/bin/hw/lhd /vendor/bin/lhd)
    [ -n "$LHD" ] || fail "lhd not found in /vendor/bin"
    getf "$LHD" "$L.new/bin/lhd" || fail "could not copy $LHD"
    LNK=$(adb shell readlink -f /system/bin/linker64 | tr -d '\r')
    getf "$LNK" "$L.new/bin/linker64" || fail "could not copy $LNK"
    CONF=$(first /vendor/etc/sensor/lhd.conf /vendor/etc/gnss/lhd.conf /vendor/etc/lhd.conf)
    [ -n "$CONF" ] || fail "lhd.conf not found in /vendor/etc"
    getf "$CONF" "$L.new/etc/lhd.conf" || fail "could not copy $CONF"
    # The libraries lhd loads, found where the dynamic linker would look.
    for lib in android.hardware.contexthub@1.0.so android.system.suspend-V1-ndk.so \
               libaconfig_storage_read_api_cc.so libapexsupport.so libbase.so libbinder_ndk.so \
               libbinder.so libc++.so libc.so libcutils.so libdl_android.so libdl.so \
               libhardware_legacy.so libhidlbase.so liblog.so libm.so libutils.so \
               libvndksupport.so libz.so server_configurable_flags.so; do
      p=$(first /vendor/lib64/$lib /system/lib64/$lib /apex/com.android.runtime/lib64/bionic/$lib \
                /apex/com.android.runtime/lib64/$lib /apex/com.android.vndk.v*/lib64/$lib \
                /system/apex/*/lib64/$lib /apex/*/lib64/$lib)
      [ -n "$p" ] || fail "library $lib not found on the phone"
      getf "$p" "$L.new/lib64/$lib" || fail "could not copy $p"
    done
    # Linux paths for logs and NV storage instead of Android's.
    # Same bytes as the hand-made file tested on the phone: the two path lines
    # lose their CR (a path must not end in one), the rest stays as stock.
    sed -e 's|^Log=[^[:space:]]*|Log=FILE|' -e 's|^LogDirectory=.*|LogDirectory=/var/log/lhd|' \
        -e 's|^NvStorageDir=.*|NvStorageDir=/var/lib/lhd/|' "$L.new/etc/lhd.conf" > "$L.new/etc/lhd-linux.conf"
    command -v clang >/dev/null || fail "clang missing (needed for the lhd shim)"
    clang --target=aarch64-linux-android30 -O2 -shared -fPIC -nostdlib \
      -o "$L.new/lib64/lhd_shim.so" "$ROOT/tools/sensorhub/lhd_shim.c" "$L.new/lib64/libc.so"
    chmod 755 "$L.new/bin/"*
    rm -rf "$L"; mv "$L.new" "$L"
    echo "  $(find "$L" -type f | wc -l) files in $L"
  fi
fi
echo "== done. These are your own phone's files: never share or commit them."
