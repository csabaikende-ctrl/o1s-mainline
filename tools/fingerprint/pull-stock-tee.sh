#!/bin/bash
# pull-stock-tee.sh - copy the TEEGRIS and fingerprint pieces of stock Lineage
# for the fingerprint port (docs/FINGERPRINT-NOTES.md).
#
# Run with the phone booted into Lineage, USB debugging on, adb root allowed.
# Read-only: it copies files from /vendor and /system, lists processes,
# device nodes, init scripts and kernel messages. It never reads /efs,
# /mnt/vendor/efs, persist or any block device, and writes nothing on the
# phone.
#
# Output: artifacts/fingerprint-stock/<timestamp>/
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
OUT="$ROOT/artifacts/fingerprint-stock/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$OUT/files"

adb wait-for-device
adb root >/dev/null 2>&1 || true
sleep 2
adb wait-for-device
[ "$(adb shell id -u | tr -d '\r')" = 0 ] || { echo "adb is not root (enable rooted debugging in Lineage)"; exit 1; }

echo "== state -> $OUT"
adb shell 'getprop ro.build.fingerprint; uname -a' > "$OUT/build.txt"
adb shell 'ls -la /dev/tz* /dev/tee* /dev/qbt* /dev/esfp* 2>&1' > "$OUT/nodes.txt" || true
adb shell 'lsmod 2>/dev/null | grep -iE "tzdev|qbt|fingerprint"' > "$OUT/modules.txt" || true
adb shell 'ps -A -o PID,USER,NAME,ARGS | grep -iE "tz|tee|biometric|fingerprint|bauth"' > "$OUT/procs.txt" || true
adb shell 'dmesg 2>/dev/null | grep -iE "tzdev|teegris|tzlog|qbt|fingerprint"' > "$OUT/dmesg.txt" || true
adb shell 'getprop | grep -iE "tee|tz|fingerprint|biometric"' > "$OUT/props.txt" || true

echo "== live device tree: qbt2000 node, its pin groups and regulator"
# Plain /proc/device-tree reads; the stock DTS has unresolved phandles, the
# running tree has the real GPIO banks and the VDD_BTP_1P8 supply.
adb shell 'for n in $(find /sys/firmware/devicetree/base -type d \( -iname "*qbt*" -o -iname "*fingerprint*" -o -iname "*btp*" \) 2>/dev/null); do echo "### $n"; for f in $n/*; do [ -f "$f" ] && { printf "%s: " "${f##*/}"; od -An -tx1 -v "$f" | tr -s " \n" " "; echo; }; done; done' > "$OUT/dt-qbt2000.txt" 2>&1 || true
adb shell 'grep -rl "VDD_BTP_1P8" /sys/firmware/devicetree/base 2>/dev/null | head -5' > "$OUT/dt-btp-regulator.txt" 2>&1 || true

echo "== init scripts that start TEE or fingerprint services"
adb shell 'grep -lsiE "tzdaemon|tzts|teegris|/dev/tz|biometrics|fingerprint" /vendor/etc/init/*.rc /system/etc/init/*.rc /vendor/etc/init/hw/*.rc' | tr -d '\r' > "$OUT/rc-list.txt" || true

echo "== libraries and binaries those need"
{
  cat "$OUT/rc-list.txt"
  adb shell 'ls /vendor/lib64/libteecl.so /vendor/lib64/libbauth*.so /vendor/lib64/libtzsl*.so /vendor/lib64/libtees*.so /vendor/bin/tz* /vendor/bin/hw/*biometrics* /vendor/bin/hw/*fingerprint* 2>/dev/null' | tr -d '\r' || true
  adb shell 'ls -d /vendor/tee /vendor/tee/driver 2>/dev/null' | tr -d '\r' || true
} | sort -u > "$OUT/pull-list.txt"
# Refuse anything outside /vendor and /system, whatever the lists say.
while read -r f; do
  case "$f" in
    /vendor/*|/system/*) ;;
    *) echo "skip (outside /vendor and /system): $f"; continue ;;
  esac
  mkdir -p "$OUT/files$(dirname "$f")"
  adb pull "$f" "$OUT/files$(dirname "$f")/" </dev/null >/dev/null 2>&1 || echo "could not pull $f"
done < "$OUT/pull-list.txt"

echo "== done"
find "$OUT/files" -type f | wc -l
cat "$OUT/procs.txt"
