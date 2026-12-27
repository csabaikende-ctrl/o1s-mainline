#!/bin/bash
# sync-overlay-modules.sh - put the current kernel build's modules into the
# tether overlay (artifacts/tether-overlay.qcow2), so a freshly flashed
# recovery kernel never boots against modules from an older build.
#
# Copies artifacts/modroot/lib/modules/<ver> (from `make modules_install
# INSTALL_MOD_PATH=artifacts/modroot`) to /usr/lib/modules/<ver> and the
# out-of-tree helpers artifacts/*.ko to /usr/local/lib, then records a stamp.
# Does nothing when the overlay already carries the same build.
#
# Called by tether-root.sh before serving; can also run on its own:
#   sudo tools/sync-overlay-modules.sh
# The overlay must not be in use (phone not booted from it).
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OVL=${OVL:-$ROOT/artifacts/tether-overlay.qcow2}
MODROOT=$ROOT/artifacts/modroot
fail() { echo "sync-modules: $*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || fail "run as root (sudo)"
[ -f "$OVL" ] || { echo "== no overlay yet: the base image is used as built"; exit 0; }
KV=$(ls "$MODROOT/lib/modules" 2>/dev/null | head -n1 || true)
if [ -z "$KV" ]; then
  echo "== no staged kernel modules in $MODROOT: leaving the overlay's modules as they are"
  echo "   (fine if you flashed the kernel this image was built with)"
  exit 0
fi
pgrep -f "qemu-nbd.*$(basename "$OVL")" >/dev/null && fail "overlay is being served; stop tether-root.sh first"

STAMP=$( { cd "$MODROOT/lib/modules/$KV" && find . -name '*.ko*' -type f -print0 | sort -z | xargs -0 sha256sum
           cd "$ROOT/artifacts" && sha256sum ./*.ko; } | sha256sum | cut -c1-16)

modprobe nbd max_part=0 2>/dev/null || true
DEV=""
for d in /sys/block/nbd*; do
  [ -e "$d/size" ] || continue
  [ "$(cat "$d/size")" = 0 ] && { DEV=/dev/${d##*/}; break; }
done
[ -n "$DEV" ] || fail "no free /dev/nbd device (is the nbd kernel module available? try: modprobe nbd)"
MNT=$(mktemp -d)
cleanup() {
  set +e
  mountpoint -q "$MNT" && umount "$MNT"
  qemu-nbd -d "$DEV" >/dev/null 2>&1
  rmdir "$MNT"
}
trap cleanup EXIT

qemu-nbd -c "$DEV" -f qcow2 "$OVL"
for i in $(seq 1 20); do [ "$(cat /sys/block/${DEV#/dev/}/size)" != 0 ] && break; sleep 0.25; done
mount -t ext4 "$DEV" "$MNT"

OLD=$(cat "$MNT/usr/lib/modules/$KV/.o1s-build-stamp" 2>/dev/null || true)
if [ "$OLD" = "$STAMP" ]; then
  echo "== overlay modules already match this kernel build ($STAMP)"
  exit 0
fi
echo "== updating overlay modules for $KV ($OLD -> $STAMP)"
mkdir -p "$MNT/usr/lib/modules/$KV"
# Replace the module tree as a whole (stale .ko files from an older config
# must not linger); keep everything else in the overlay as it is.
rm -rf "$MNT/usr/lib/modules/$KV/kernel"
cp -a "$MODROOT/lib/modules/$KV/." "$MNT/usr/lib/modules/$KV/"
rm -f "$MNT/usr/lib/modules/$KV/build" "$MNT/usr/lib/modules/$KV/source"
# The staging tree belongs to the build user; on the phone it must be root's.
chown -R 0:0 "$MNT/usr/lib/modules/$KV"
for k in "$ROOT"/artifacts/*.ko; do
  install -m644 "$k" "$MNT/usr/local/lib/$(basename "$k")"
done
# Out-of-tree modules installed on the phone live in updates/ (sensor hub,
# ...) and survive the copy above, but the copied modules.dep does not list
# them: index the whole tree again.
depmod -b "$MNT/usr" "$KV"
echo "$STAMP" > "$MNT/usr/lib/modules/$KV/.o1s-build-stamp"
sync
echo "== overlay modules updated ($(find "$MNT/usr/lib/modules/$KV/kernel" -name '*.ko*' | wc -l) modules + $(ls "$ROOT"/artifacts/*.ko | wc -l) helpers)"
