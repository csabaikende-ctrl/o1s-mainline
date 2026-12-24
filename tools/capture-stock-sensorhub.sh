#!/bin/bash
# capture-stock-sensorhub.sh - record how stock Lineage brings up the
# BCM4774 sensor hub, as a reference for the mainline port.
#
# Run with the phone booted into Lineage, USB debugging on, adb root allowed.
# It only reads plain sysfs/proc state (no debugfs: register dumps can
# reboot the stock kernel), toggles the stock driver's own SPI frame logging
# ("SSI:DEBUG=1" written to /dev/bbd_control) and restarts the lhd daemon once, which
# Android itself restarts; lhd then resets the hub and downloads its patch
# again while every SPI frame is logged. Nothing is written to partitions.
#
# Output: artifacts/sensorhub-stock/<timestamp>/
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT="$ROOT/artifacts/sensorhub-stock/$(date +%Y%m%d-%H%M%S)"
SECS=${SECS:-90}
mkdir -p "$OUT"

adb wait-for-device
adb root >/dev/null 2>&1 || true
sleep 2
adb wait-for-device
[ "$(adb shell id -u | tr -d '\r')" = 0 ] || { echo "adb is not root (enable rooted debugging in Lineage)"; exit 1; }

echo "== static state -> $OUT"
adb shell 'getprop ro.build.fingerprint; uname -a' > "$OUT/build.txt"
# No debugfs reads here: clk_summary (and register dumps in general) touch
# blocks in powered-off domains, and the Samsung kernel reboots on the
# resulting bus error. Never touch /sys/bbd/* either: Samsung registered
# those attributes with the wrong callback type, and the stock kernel's CFI
# check panics on any read or write (seen in pstore: __cfi_check_fail in
# broadcom_sensorhub via kobj_attr_show). /dev/bbd_control reaches the same
# bbd_control() handler safely. The command must be NUL-terminated because
# the driver does not terminate the copied string.
adb shell 'ls -la /dev/bbd* /dev/ttyBCM; ls -la /sys/class/sec/sensorhub /sys/class/sec/gps 2>/dev/null' > "$OUT/nodes.txt" 2>&1 || true
adb shell 'for f in /sys/class/spi_master/spi*/device/of_node/compatible; do echo "$f: $(cat $f | tr "\0" " ")"; done; ls /sys/bus/spi/devices; for p in /sys/bus/spi/devices/*; do echo "$p: $(cat $p/modalias)"; done' > "$OUT/spi.txt" 2>&1 || true
adb shell 'cat /proc/interrupts' > "$OUT/interrupts-before.txt"
adb shell 'ps -A -o PID,NAME,ARGS | grep -iE "lhd|gpsd|sensor"' > "$OUT/procs.txt" || true

echo "== recording kernel log + lhd logcat for ${SECS}s"
adb shell 'dmesg -c >/dev/null 2>&1; logcat -c' || true
adb shell 'cat /proc/kmsg' > "$OUT/kmsg.txt" 2>&1 &
KPID=$!
adb logcat -v monotonic > "$OUT/logcat.txt" 2>&1 &
LPID=$!
sleep 2

echo "== enabling stock SPI frame logging and restarting lhd"
adb shell 'printf "SSI:DEBUG=1\\000" > /dev/bbd_control; printf "PZC:DEBUG=1\\000" > /dev/bbd_control; pkill -x lhd; true'
sleep "$SECS"
adb shell 'printf "SSI:DEBUG=0\\000" > /dev/bbd_control; printf "PZC:DEBUG=0\\000" > /dev/bbd_control; true'
sleep 1
kill $KPID $LPID 2>/dev/null || true
wait 2>/dev/null || true
adb shell 'cat /proc/interrupts' > "$OUT/interrupts-after.txt"
adb shell 'cat /sys/class/sensors/*/name 2>/dev/null; dumpsys sensorservice 2>/dev/null | head -60' > "$OUT/sensors.txt" || true

echo "== done"
wc -l "$OUT"/kmsg.txt "$OUT"/logcat.txt
grep -c "SSPBBD\|#[0-9]\{6\}D" "$OUT/kmsg.txt" || true
echo "saved in $OUT"
