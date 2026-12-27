#!/bin/bash
# Phone side of tools/controller/install-hid-microsoft.sh; runs as root.
# Needs hid-microsoft.ko next to it.
set -euo pipefail
D=$(cd "$(dirname "$0")" && pwd)
KV=$(uname -r)
V=$(modinfo -F vermagic "$D/hid-microsoft.ko" | cut -d' ' -f1)
[ "$V" = "$KV" ] || { echo "module is for $V, the phone runs $KV: rebuild it" >&2; exit 1; }
install -D -m644 "$D/hid-microsoft.ko" "/lib/modules/$KV/updates/hid-microsoft.ko"
depmod -a
modprobe hid-microsoft
# A controller that is already connected was left unbound by hid-generic:
# offer it to the new driver.
for h in /sys/bus/hid/devices/0005:045E:*; do
  [ -e "$h" ] && [ ! -e "$h/driver" ] || continue
  echo "${h##*/}" > /sys/bus/hid/drivers/microsoft/bind 2>/dev/null || true
done
sleep 1
journalctl -k -b -o cat | grep -E "microsoft|Xbox" | tail -n 4 || true
grep -A4 'Xbox' /proc/bus/input/devices | sed -n '1,5p' || true
