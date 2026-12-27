#!/bin/bash
# grow-image.sh - grow the rootfs image (sparse file) and its ext4 filesystem.
# Usage: sudo tools/grow-image.sh [SIZE]      (default 32G; never shrinks)
#
# The image must not be in use (QEMU, a mount, or the tethered-boot NBD
# server). A tether overlay on top of the old size is refused: delete
# artifacts/tether-overlay.qcow2 first so the next tethered boot sees the
# new size.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
IMG=${IMG:-$ROOT/artifacts/rootfs-o1s.img}
SIZE=${1:-32G}
fail() { echo "grow-image: $*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || fail "run as root (sudo)"
[ -f "$IMG" ] || fail "missing $IMG"
# The overlay sits on the default image only (other images have their own).
[ "$IMG" -ef "$ROOT/artifacts/rootfs-o1s.img" ] && [ -e "$ROOT/artifacts/tether-overlay.qcow2" ] && \
  fail "delete artifacts/tether-overlay.qcow2 first (it was made for the old size)"
losetup -j "$IMG" | grep -q . && fail "$IMG is attached to a loop device (mounted or in use)"
pgrep -f "qemu.*$(basename "$IMG")" >/dev/null && fail "$IMG is in use by QEMU / qemu-nbd"

want=$(numfmt --from=iec "${SIZE%B}")
have=$(stat -c %s "$IMG")
[ "$want" -gt "$have" ] || { echo "== $IMG is already $(numfmt --to=iec "$have"), nothing to do"; exit 0; }

e2fsck -pf "$IMG" >/dev/null || [ $? -le 1 ] || fail "e2fsck found problems it could not fix"
truncate -s "$want" "$IMG"
resize2fs "$IMG" >/dev/null
e2fsck -pf "$IMG" >/dev/null || [ $? -le 1 ] || fail "e2fsck after resize failed"
echo "== $IMG: $(numfmt --to=iec "$have") -> $(numfmt --to=iec "$want")"
du -h --apparent-size "$IMG"; du -h "$IMG"
