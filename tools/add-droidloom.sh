#!/bin/bash
# add-droidloom.sh - add Droidloom (Android apps as Wayland windows,
# https://github.com/denialwm/droidloom) and optionally its Google apps
# (Play Store, Play services, Google Services Framework) to a finished
# artifacts/rootfs-o1s.img.
#
# Droidloom's Arch Linux ARM repository publishes UNSIGNED packages over
# HTTPS (SigLevel = Never, scoped to [droidloom] only; see its
# docs/INSTALL.md). Every other repository keeps its signature checking.
#
# The image is grown first: Droidloom is ~2.5 GiB installed (+~0.5 GiB for
# GApps) and wants 20 GiB free for Android app data on the device. A native
# install grows to the whole userdata partition on first boot anyway.
#
# Needs root, qemu-user-static binfmt and arch-install-scripts, like
# build-rootfs.sh. The kernel must have Rust Binder + binderfs (o1s-phosh
# fragment); Android data is created on the phone at the first
# `droidloomctl start`, run as the user inside the Phosh session.
#
# Usage: sudo tools/add-droidloom.sh [--no-gapps]
#   IMG=artifacts/rootfs-o1s.img  GROW_TO=16G
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
IMG=${IMG:-$ROOT/artifacts/rootfs-o1s.img}
GROW_TO=${GROW_TO:-16G}
GAPPS=1
[ "${1:-}" = "--no-gapps" ] && GAPPS=0

fail() { echo "add-droidloom: $*" >&2; exit 1; }
OVL=$ROOT/artifacts/tether-overlay.qcow2
# The tethered overlay records the phone's changes on top of this image's
# blocks; changing the image underneath it corrupts what the phone sees.
[ "$IMG" -ef "$ROOT/artifacts/rootfs-o1s.img" ] && [ -e "$OVL" ] && \
  fail "$OVL exists: stop tether-root.sh and delete the overlay first (the phone's changes in it, e.g. the SSH key, are lost)"
[ "$(id -u)" = 0 ] || fail "run as root (sudo)"
[ -f "$IMG" ] || fail "missing $IMG (run tools/build-rootfs.sh first)"
command -v arch-chroot >/dev/null || fail "arch-chroot missing"
[ -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ] || fail "no qemu-aarch64 binfmt handler"

CUR=$(stat -c %s "$IMG")
WANT=$(numfmt --from=iec "$GROW_TO")
if [ "$WANT" -gt "$CUR" ]; then
  echo "== growing $IMG to $GROW_TO"
  e2fsck -fy "$IMG" >/dev/null || [ $? -le 1 ]
  truncate -s "$GROW_TO" "$IMG"
  resize2fs "$IMG" >/dev/null
fi

MNT=$(mktemp -d /tmp/o1s-droidloom.XXXXXX)
LOOP=$(losetup --find --show "$IMG")
cleanup() { set +e; umount -R "$MNT" 2>/dev/null; losetup -d "$LOOP"; rmdir "$MNT"; }
trap cleanup EXIT
mount "$LOOP" "$MNT"
[ -e "$MNT/etc/arch-release" ] || fail "$IMG does not look like the o1s rootfs"

# Refresh the kernel modules from the latest tools/build.sh run (the Rust
# Binder kernel), so the image matches the boot image that gets flashed.
MODROOT=${MODROOT:-$ROOT/artifacts/modroot}
if [ -d "$MODROOT/lib/modules" ]; then
  echo "== refreshing kernel modules from $MODROOT"
  rm -rf "$MNT"/usr/lib/modules/*+
  cp -a "$MODROOT"/lib/modules/. "$MNT/usr/lib/modules/"
  cp "$ROOT"/artifacts/*.ko "$MNT/usr/local/lib/" 2>/dev/null || true
fi

echo "== adding the [droidloom] repository (unsigned, HTTPS, scoped)"
if ! grep -q '^\[droidloom\]' "$MNT/etc/pacman.conf"; then
  cat >> "$MNT/etc/pacman.conf" <<'EOF'

# Droidloom (denialwm/droidloom). Unsigned packages over HTTPS; the Never
# policy applies to this repository only.
[droidloom]
SigLevel = Never
Server = https://denialwm.github.io/droidloom/$arch
CacheServer = https://github.com/denialwm/droidloom/releases/download/packages
EOF
fi

PKGS="droidloom-runtime droidloom-image"
[ "$GAPPS" = 1 ] && PKGS="$PKGS droidloom-gapps"
echo "== installing $PKGS"
arch-chroot "$MNT" /bin/bash -euo pipefail -c "pacman -Syu --noconfirm --needed $PKGS && pacman -Scc --noconfirm >/dev/null"

# Start the runtime with the user session on the phone (first start still
# needs the user's `droidloomctl start` for the polkit prompt).
U=$(awk -F: '$3==1000{print $1}' "$MNT/etc/passwd")
echo "== installed for user ${U:-?}. On the phone, in Console: droidloomctl start"
df -h "$MNT" | tail -1
