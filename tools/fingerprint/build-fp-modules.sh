#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0
# Build the fingerprint research modules against the port's kernel tree:
#
#   qbt2000-o1s.ko  sensor power/interrupt driver (kernel/drivers/fingerprint)
#   tzdev.ko        Samsung TEEGRIS driver, Samsung's source + our 7.4 patch
#
# Compile only: nothing is installed or loaded. Needs a built kernel tree
# (tools/build.sh) and Samsung's kernel source for tzdev.
#
#   tools/fingerprint/build-fp-modules.sh
#
# Env:
#   KDIR            built kernel tree (default: linux/)
#   SAMSUNG_KERNEL  Samsung SM-G991B kernel source with drivers/misc/tzdev
#                   (default: ../sources/lineage-kernel). To get it:
#                   git clone --filter=blob:none \
#                     https://github.com/Miku-Picked-UI/android_kernel_samsung_universal2100
#   KERNEL_LLVM     1 = clang/lld (match how the kernel was built)
#   SKIP_TZDEV=1    build only qbt2000-o1s.ko
#
# Output: artifacts/fp-modules/*.ko
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
KDIR=${KDIR:-$ROOT/linux}
SAMSUNG_KERNEL=${SAMSUNG_KERNEL:-$ROOT/../sources/lineage-kernel}
KERNEL_LLVM=${KERNEL_LLVM:-1}
SKIP_TZDEV=${SKIP_TZDEV:-0}
WORK=$ROOT/artifacts/fp-build
OUT=$ROOT/artifacts/fp-modules

die() { echo "ERROR: $*" >&2; exit 1; }

[ -f "$KDIR/Module.symvers" ] && [ -f "$KDIR/.config" ] ||
	die "$KDIR is not a built kernel tree (run tools/build.sh first)"
if [ "$KERNEL_LLVM" = 1 ]; then
	MAKE=(make -C "$KDIR" ARCH=arm64 LLVM=1)
else
	MAKE=(make -C "$KDIR" ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-)
fi

case "$WORK" in "$ROOT"/artifacts/*) rm -rf -- "$WORK" ;; *) die "bad work dir" ;; esac
mkdir -p "$WORK/qbt2000" "$OUT"

echo "== qbt2000-o1s"
cp "$ROOT/kernel/drivers/fingerprint/qbt2000-o1s.c" "$WORK/qbt2000/"
echo 'obj-m += qbt2000-o1s.o' > "$WORK/qbt2000/Makefile"
"${MAKE[@]}" M="$WORK/qbt2000" W=1 modules > "$WORK/qbt2000.log" 2>&1 ||
	{ tail -20 "$WORK/qbt2000.log"; die "qbt2000-o1s build failed (log: $WORK/qbt2000.log)"; }
cp "$WORK/qbt2000/qbt2000-o1s.ko" "$OUT/"

if [ "$SKIP_TZDEV" != 1 ]; then
	echo "== tzdev"
	[ -d "$SAMSUNG_KERNEL/drivers/misc/tzdev" ] || [ -d "$SAMSUNG_KERNEL/.git" ] ||
		die "no Samsung kernel source at $SAMSUNG_KERNEL (set SAMSUNG_KERNEL, see the header)"
	mkdir -p "$WORK/tz"
	if git -C "$SAMSUNG_KERNEL" rev-parse --git-dir >/dev/null 2>&1; then
		git -C "$SAMSUNG_KERNEL" archive --format=tar HEAD drivers/misc/tzdev | tar -x -C "$WORK/tz"
	else
		mkdir -p "$WORK/tz/drivers/misc"
		cp -r "$SAMSUNG_KERNEL/drivers/misc/tzdev" "$WORK/tz/drivers/misc/"
	fi
	patch -d "$WORK/tz" -p1 -s < "$ROOT/kernel/drivers/tzdev/tzdev-o1s-7.4.patch" ||
		die "the tzdev patch does not apply (different Samsung source?)"
	"${MAKE[@]}" M="$WORK/tz/drivers/misc/tzdev" modules > "$WORK/tzdev.log" 2>&1 ||
		{ tail -20 "$WORK/tzdev.log"; die "tzdev build failed (log: $WORK/tzdev.log)"; }
	cp "$WORK/tz/drivers/misc/tzdev/tzdev.ko" "$OUT/"
fi

echo "== done"
for k in "$OUT"/*.ko; do
	printf '  %s  %s\n' "$(basename "$k")" "$(modinfo -F vermagic "$k" 2>/dev/null)"
done
echo "Not installed. Research only: docs/FINGERPRINT-NOTES.md"
