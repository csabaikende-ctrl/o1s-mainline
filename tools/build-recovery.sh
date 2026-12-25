#!/bin/bash
# build-recovery.sh - pack the mainline kernel into a RECOVERY image for a
# tethered test boot: normal power-on keeps booting Android from BOOT, while
# Volume Up + Power starts this kernel, whose root filesystem is served by the
# PC over USB (tools/tether-root.sh). Userdata is never touched in this mode.
#
# Base: the phone's own recovery partition (reference/recovery-lineage.img,
# pulled with adb). Same stub + Image + DTB as the boot image; the DTB's
# bootargs get "o1s.root=nbd". Output: artifacts/recovery-o1s-tethered.img
# and the Brokkr/Odin tar artifacts/odin/o1s-recovery-tethered.tar(.md5).
#
# O1S_ROOT=data builds the native dual-boot variant instead: root is
# /data/o1s-linux/rootfs.img on Android's userdata (installed by the helper
# app). Output: artifacts/recovery-o1s-native.img (+ tar). That mode needs a
# ROM build without metadata encryption.
#
# Undo: flash reference/recovery-lineage.img back to RECOVERY (Brokkr AP tar:
# tools/build-recovery.sh --restore-tar). Nothing is flashed by this script.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
BASE=${BASE:-reference/recovery-lineage.img}
MODE=${O1S_ROOT:-nbd}
case $MODE in
nbd) OUT=artifacts/recovery-o1s-tethered.img; TAR=artifacts/odin/o1s-recovery-tethered.tar ;;
data) OUT=artifacts/recovery-o1s-native.img; TAR=artifacts/odin/o1s-recovery-native.tar ;;
*) echo "build-recovery: O1S_ROOT must be nbd or data" >&2; exit 1 ;;
esac
fail() { echo "build-recovery: $*" >&2; exit 1; }

mk_tar() {   # mk_tar <image> <name-in-tar> <tar>
  local d; d=$(mktemp -d)
  cp "$1" "$d/$2"
  mkdir -p artifacts/odin
  tar -C "$d" -H ustar -cf "$3" "$2"
  cp "$3" "$3.md5"; md5sum -t "$3" | sed "s|  .*/|  |" >> "$3.md5"
  rm -rf "$d"
  echo "== $3(.md5)"
}

[ -f "$BASE" ] || fail "missing $BASE (a backup of your own recovery partition; set BASE=path/to/recovery.img)"
[ "$(head -c 8 "$BASE")" = "ANDROID!" ] || fail "$BASE is not an Android boot image"

if [ "${1:-}" = "--restore-tar" ]; then
  mk_tar "$BASE" recovery.img artifacts/odin/o1s-recovery-RESTORE-lineage.tar
  exit 0
fi

for f in artifacts/Image artifacts/exynos2100-o1s.dtb bootloader/pack.py; do [ -f "$f" ] || fail "missing $f (run tools/build.sh)"; done
command -v fdtput >/dev/null || fail "fdtput missing (dtc)"

DTB=$(mktemp --suffix=.dtb); trap 'rm -f "$DTB"' EXIT
cp artifacts/exynos2100-o1s.dtb "$DTB"
ARGS=$(fdtget "$DTB" /chosen bootargs)
ARGS=$(echo " $ARGS " | sed 's/ o1s\.root=[a-z]* / /g; s/ o1s\.dualboot=[0-9]* / /g; s/^ *//; s/ *$//')
ARGS="$ARGS o1s.root=$MODE"
# Token the Android helper app looks for before flashing. It must appear only
# in the native build's bootargs, never in any script text inside the image.
[ "$MODE" = data ] && ARGS="$ARGS o1s.dualboot=1"
fdtput -t s "$DTB" /chosen bootargs "$ARGS"
echo "== bootargs: $ARGS"

python3 bootloader/pack.py "$BASE" "$OUT" --image artifacts/Image --dtb "$DTB" --delay-ms 3000
[ "$(stat -c %s "$OUT")" -le $((64*1024*1024)) ] || fail "$OUT is larger than the 64 MiB recovery partition"
mk_tar "$OUT" recovery.img "$TAR"
mk_tar "$BASE" recovery.img artifacts/odin/o1s-recovery-RESTORE-lineage.tar
sha256sum "$OUT"
