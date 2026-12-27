#!/bin/bash
# add-mesa-g78.sh - build Mesa with the Exynos 2100 Mali-G78 model entry
# (GPU_PROD_ID 0x9202, mesa/patch_mesa_g78.py) inside the rootfs image and
# install it to /opt/mesa-g78, then point the Denial and Phosh sessions at it.
#
# Stock Mesa does not list this G78, so Panfrost refuses it and everything is
# drawn by llvmpipe on the CPU. The system Mesa package stays untouched (QEMU
# and other GPUs keep using it); only the phone shells load /opt/mesa-g78.
#
# Runs under qemu-user emulation: expect several hours on a 4-core laptop.
# Re-running reuses the configured build directory and only rebuilds changes.
#
# IMPORTANT: a tethered-boot overlay (artifacts/tether-overlay.qcow2) sits on
# top of this image; changing the image underneath it would corrupt what the
# phone sees. This script refuses to run while the overlay exists.
#
# Usage: sudo tools/add-mesa-g78.sh      (IMG=artifacts/rootfs-o1s.img)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
IMG=${IMG:-$ROOT/artifacts/rootfs-o1s.img}
OVL=$ROOT/artifacts/tether-overlay.qcow2
VER=26.3.2
SHA=a517285df253e605b5f5cb3ed600c2b2d44540e32ce46aa118d244bec89b103d
PREFIX=/opt/mesa-g78
fail() { echo "add-mesa-g78: $*" >&2; exit 1; }

[ "$(id -u)" = 0 ] || fail "run as root (sudo)"
[ -f "$IMG" ] || fail "missing $IMG"
# The overlay sits on the default image only (other images, e.g.
# artifacts/full/, have their own).
[ "$IMG" -ef "$ROOT/artifacts/rootfs-o1s.img" ] && [ -e "$OVL" ] && \
  fail "$OVL exists: stop tether-root.sh and delete the overlay first (the phone's changes in it, e.g. the SSH key, are lost)"
command -v arch-chroot >/dev/null || fail "arch-chroot missing (arch-install-scripts)"
[ -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ] || fail "no qemu-aarch64 binfmt handler"
pgrep -f "qemu-system-aarch64.*$(basename "$IMG")" >/dev/null && fail "the image is in use by QEMU"

CACHE=$ROOT/artifacts/mesa
mkdir -p "$CACHE"
TARBALL=$CACHE/mesa-$VER.tar.xz
[ -f "$TARBALL" ] || curl -fL --proto '=https' -o "$TARBALL" "https://archive.mesa3d.org/mesa-$VER.tar.xz"
echo "$SHA  $TARBALL" | sha256sum -c - >/dev/null || fail "mesa-$VER.tar.xz checksum mismatch"

MNT=$(mktemp -d); LOOP=""
cleanup() { set +e; umount -R "$MNT" 2>/dev/null; [ -n "$LOOP" ] && losetup -d "$LOOP"; rmdir "$MNT"; }
trap cleanup EXIT
LOOP=$(losetup --find --show "$IMG")
mount "$LOOP" "$MNT"
R=$MNT
ch() { arch-chroot "$R" /bin/bash -euo pipefail -c "$1"; }

pacman_q() { ch "pacman -Q mesa" | awk '{print $2}'; }
echo "== image Mesa: $(pacman_q) (building $VER with the G78 entry)"

B=/var/tmp/mesa-g78
if [ ! -f "$R$B/src/src/panfrost/model/pan_model.c.pre-g78" ]; then
  echo "== unpacking and patching Mesa $VER"
  rm -rf "$R$B"; mkdir -p "$R$B/src"
  tar -xJf "$TARBALL" -C "$R$B/src" --strip-components=1
  (cd "$R$B/src" && python3 -I "$ROOT/mesa/patch_mesa_g78.py")
fi
grep -q 'PAN_PROD_ID(9, 2, 2)' "$R$B/src/src/panfrost/model/pan_model.c" || fail "G78 patch missing"

MAKEDEPS="pkgconf python-ply glslang meson ninja gcc python-mako python-yaml python-packaging wayland-protocols clang libclc spirv-llvm-translator byacc flex bison libxshmfence libxxf86vm libxrandr"
echo "== build dependencies"
# Remember which build-only packages were added, to remove exactly those later.
ch "for p in $MAKEDEPS; do pacman -Q \$p >/dev/null 2>&1 || echo \$p; done >> $B/added-makedeps; sort -u -o $B/added-makedeps $B/added-makedeps"
# Refresh the package databases with a full upgrade (the mirror drops old
# versions; a partial -Sy upgrade would risk mismatched libraries).
ch "pacman -Syu --noconfirm --needed $MAKEDEPS llvm elfutils"

if [ ! -f "$R$B/build/build.ninja" ]; then
  echo "== configure (Panfrost only)"
  rm -rf "$R$B/build"   # leftovers of a failed configure confuse meson
  ch "meson setup $B/build $B/src --prefix=$PREFIX --libdir=lib --buildtype=release \
    -Dgallium-drivers=panfrost,llvmpipe -Dvulkan-drivers= -Dplatforms=x11,wayland -Dglx=dri \
    -Degl=enabled -Dgbm=enabled -Dglvnd=enabled -Dgles1=disabled -Dgles2=enabled \
    -Dllvm=enabled -Dmesa-clc=auto -Dvideo-codecs= -Dvalgrind=disabled \
    -Dlibunwind=disabled -Dlmsensors=disabled -Dtools="
fi

echo "== compiling under emulation ($(nproc) jobs). This takes hours; it can be"
echo "   interrupted and resumed by running this script again."
ch "ninja -C $B/build -j$(nproc)"

echo "== install to $PREFIX"
ch "rm -rf $PREFIX && ninja -C $B/build install >/dev/null"
[ -f "$R$PREFIX/share/glvnd/egl_vendor.d/50_mesa.json" ] || fail "install incomplete (no EGL vendor file)"

echo "== point the phone shells at it"
for unit in denial-o1s phosh; do
  mkdir -p "$R/etc/systemd/system/$unit.service.d"
  cat > "$R/etc/systemd/system/$unit.service.d/30-mesa-g78.conf" <<CONF
# Mesa with the Exynos 2100 Mali-G78 (0x9202) entry, tools/add-mesa-g78.sh
[Service]
Environment=LD_LIBRARY_PATH=$PREFIX/lib
Environment=__EGL_VENDOR_LIBRARY_FILENAMES=$PREFIX/share/glvnd/egl_vendor.d/50_mesa.json
Environment=GBM_BACKENDS_PATH=$PREFIX/lib/gbm
CONF
done

# Everything else (Droidloom's host services, apps started outside the shell,
# root daemons) must find the same libEGL_mesa/libgbm: put the prefix ahead of
# /usr/lib in the dynamic linker search path system-wide.
echo "$PREFIX/lib" > "$R/etc/ld.so.conf.d/00-mesa-g78.conf"
ch ldconfig

echo "== removing build-only dependencies and the build tree"
ADDED=$(tr '\n' ' ' < "$R$B/added-makedeps")
[ -n "${ADDED// }" ] && ch "pacman -Rns --noconfirm $ADDED" || true
rm -rf "$R$B"
du -sh "$R$PREFIX"
echo "== done. Boot tethered again (a fresh overlay is created) to test."
