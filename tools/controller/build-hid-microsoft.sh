#!/bin/bash
# build-hid-microsoft.sh - build hid-microsoft.ko (Xbox controllers over
# Bluetooth, with rumble) as an out-of-tree module for the running o1s
# kernel, plus kernel/drivers/hid-microsoft/xbox-bt-rdesc.patch, which
# completes the truncated report descriptor of model 1708 (firmware 5.x).
# The kernel config has CONFIG_HID_MICROSOFT off, so nothing in the kernel
# image changes: the module loads into the existing 7.4 build.
#   tools/controller/build-hid-microsoft.sh   -> artifacts/hid-modules/
# Env: KDIR (default linux/), KERNEL_LLVM=1 (match the kernel build).
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
KDIR=${KDIR:-$ROOT/linux}
OUT=$ROOT/artifacts/hid-modules
PATCH=$ROOT/kernel/drivers/hid-microsoft/xbox-bt-rdesc.patch
fail() { echo "build-hid-microsoft: $*" >&2; exit 1; }
[ -f "$KDIR/Module.symvers" ] || fail "no built kernel in $KDIR (tools/build.sh)"
[ -f "$PATCH" ] || fail "missing $PATCH"
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
mkdir -p "$W/a/drivers/hid"
cp "$KDIR/drivers/hid/hid-microsoft.c" "$W/a/drivers/hid/"
(cd "$W/a" && patch -p1 --quiet < "$PATCH") || fail "patch does not apply to $KDIR/drivers/hid/hid-microsoft.c"
mkdir -p "$W/m"
cp "$W/a/drivers/hid/hid-microsoft.c" "$W/m/"
printf 'obj-m += hid-microsoft.o\nccflags-y += -I$(srctree)/drivers/hid\n' > "$W/m/Kbuild"
if [ "${KERNEL_LLVM:-1}" = 1 ]; then MAKE=(make -C "$KDIR" ARCH=arm64 LLVM=1)
else MAKE=(make -C "$KDIR" ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-); fi
"${MAKE[@]}" M="$W/m" W=1 modules
mkdir -p "$OUT"
install -m644 "$W/m/hid-microsoft.ko" "$OUT/"
echo "== $OUT/hid-microsoft.ko ($(modinfo -F vermagic "$OUT/hid-microsoft.ko"))"
