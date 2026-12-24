#!/bin/bash
# pack-odin.sh - wrap the built images as Odin-style tar archives for
# Odin-protocol flashers (Brokkr, Odin, Thor). Load the tar in the AP slot.
# The image file names inside the tar select the PIT partition:
#   boot.img          -> BOOT      (the mainline kernel + stub)
#   userdata.img.lz4  -> USERDATA  (native Linux root; ERASES Android data)
#
# Usage, from the repo root after tools/build.sh (and build-rootfs.sh):
#   tools/pack-odin.sh            -> artifacts/odin/o1s-mainline-boot.tar
#   tools/pack-odin.sh --rootfs   -> also artifacts/odin/o1s-mainline-userdata.tar
#
# Never pack sboot/pit/modem/efs/sec_efs/cpefs images here.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
OUT=artifacts/odin
BOOT=${BOOT:-artifacts/boot-o1s-mainline.img}
ROOTFS=${ROOTFS:-artifacts/rootfs-o1s.img}

fail() { echo "pack-odin: $*" >&2; exit 1; }
[ -f "$BOOT" ] || fail "missing $BOOT (run tools/build.sh)"
[ "$(head -c 8 "$BOOT")" = "ANDROID!" ] || fail "$BOOT is not an Android boot image"
[ "$(stat -c %s "$BOOT")" -le 67108864 ] || fail "$BOOT is larger than the 64 MiB boot partition"

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$OUT"

cp "$BOOT" "$T/boot.img"
tar -H ustar -C "$T" -cf "$OUT/o1s-mainline-boot.tar" boot.img
md5sum "$OUT/o1s-mainline-boot.tar" | sed "s|$OUT/||" > "$T/sum"
# Odin verifies an appended md5 when the file is named .tar.md5.
cat "$OUT/o1s-mainline-boot.tar" > "$OUT/o1s-mainline-boot.tar.md5"
(cd "$OUT" && md5sum o1s-mainline-boot.tar | sed 's/ .*//' | tr -d '\n' && echo "  o1s-mainline-boot.tar") >> "$OUT/o1s-mainline-boot.tar.md5"
echo "wrote $OUT/o1s-mainline-boot.tar(.md5)"

if [ "${1:-}" = "--rootfs" ]; then
  [ -f "$ROOTFS" ] || fail "missing $ROOTFS (run tools/build-rootfs.sh)"
  command -v lz4 >/dev/null || fail "lz4 missing"
  echo "== compressing rootfs (sparse ext4 -> lz4)"
  lz4 -q -9 -B6 --content-size "$ROOTFS" "$T/userdata.img.lz4"
  tar -H ustar -C "$T" -cf "$OUT/o1s-mainline-userdata.tar" userdata.img.lz4
  echo "wrote $OUT/o1s-mainline-userdata.tar (flashing it ERASES Android userdata)"
fi
ls -lh "$OUT"
