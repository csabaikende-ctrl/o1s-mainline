#!/bin/bash
# build-busybox.sh - build the static ARM64 busybox the initramfs needs
# (artifacts/busybox), from the official busybox.net source.
#
# The source tarball is checked against a pinned SHA-256 before use.
# Needs: curl (or a tarball already in BB_DL), make, aarch64-linux-gnu-gcc
# (Arch: pacman -S aarch64-linux-gnu-gcc, which brings the static glibc).
#
# Usage: tools/build-busybox.sh      (CROSS_USER=aarch64-linux-gnu- BB_DL=dir)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
VER=1.37.0
SHA256=3311dff32e746499f4df0d5df04d7eb396382d7e108bb9250e7b519b837043a4
CROSS_USER=${CROSS_USER:-aarch64-linux-gnu-}
BB_DL=${BB_DL:-$ROOT/artifacts/src}
WORK=$ROOT/artifacts/busybox-build
TAR=$BB_DL/busybox-$VER.tar.bz2
fail() { echo "build-busybox: $*" >&2; exit 1; }
command -v "${CROSS_USER}gcc" >/dev/null || fail "${CROSS_USER}gcc missing (pacman -S aarch64-linux-gnu-gcc, or set CROSS_USER=...)"
command -v make >/dev/null || fail "make missing (pacman -S base-devel)"

mkdir -p "$BB_DL"
if [ ! -f "$TAR" ]; then
  command -v curl >/dev/null || fail "curl missing, and no $TAR"
  echo "== downloading busybox $VER from busybox.net"
  curl -fL --proto '=https' --tlsv1.2 -o "$TAR.part" "https://busybox.net/downloads/busybox-$VER.tar.bz2"
  mv "$TAR.part" "$TAR"
fi
echo "$SHA256  $TAR" | sha256sum -c --quiet - || { rm -f -- "$TAR"; fail "checksum mismatch: deleted $TAR, try again"; }
echo "== source checksum ok"

case "$WORK" in "$ROOT"/artifacts/*) rm -rf -- "$WORK";; *) fail "unexpected WORK=$WORK";; esac
mkdir -p "$WORK"
tar -xjf "$TAR" -C "$WORK" --strip-components=1
cd "$WORK"

M=(make -s ARCH=arm64 CROSS_COMPILE="$CROSS_USER")
"${M[@]}" defconfig >/dev/null
# Static binary; drop tc (does not build against current kernel headers) and
# the x86-only SHA hardware acceleration.
sed -i \
  -e 's/^# CONFIG_STATIC is not set/CONFIG_STATIC=y/' \
  -e 's/^CONFIG_TC=y/# CONFIG_TC is not set/' \
  -e 's/^CONFIG_FEATURE_TC_INGRESS=y/# CONFIG_FEATURE_TC_INGRESS is not set/' \
  -e 's/^CONFIG_SHA1_HWACCEL=y/# CONFIG_SHA1_HWACCEL is not set/' \
  -e 's/^CONFIG_SHA256_HWACCEL=y/# CONFIG_SHA256_HWACCEL is not set/' \
  .config
"${M[@]}" oldconfig </dev/null >/dev/null
grep -q '^CONFIG_STATIC=y' .config || fail "could not enable CONFIG_STATIC"

echo "== building (a few minutes)"
"${M[@]}" -j"$(nproc)" busybox 2>&1 | grep -vE "warning: Using '.*' in statically linked|^/usr/.*: in function" || true
[ -x busybox ] || fail "build failed (run 'make ARCH=arm64 CROSS_COMPILE=$CROSS_USER' in $WORK to see why)"
if command -v file >/dev/null; then
  file busybox | grep -q "ARM aarch64.*statically linked" || fail "result is not a static ARM64 binary: $(file busybox)"
fi

install -m755 busybox "$ROOT/artifacts/busybox"
echo "== done: artifacts/busybox ($(du -h "$ROOT/artifacts/busybox" | cut -f1), busybox $VER, static ARM64)"
