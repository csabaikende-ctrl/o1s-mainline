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
#
# LIVE=1: run on the phone itself and install into its running root
# filesystem instead of an image (native ARM, much faster than emulation; on a
# tethered boot the changes land in the overlay). tools/addon-on-phone.sh does
# this over SSH. Nothing is grown in this mode: the disk must already have room.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
IMG=${IMG:-$ROOT/artifacts/rootfs-o1s.img}
GROW_TO=${GROW_TO:-16G}
GAPPS=1
[ "${1:-}" = "--no-gapps" ] && GAPPS=0

fail() { echo "add-droidloom: $*" >&2; exit 1; }
LIVE=${LIVE:-0}
[ "$(id -u)" = 0 ] || fail "run as root (sudo)"
if [ "$LIVE" = 1 ]; then
  [ "$(uname -m)" = aarch64 ] || fail "LIVE=1 runs on the phone, not on the build PC"
  [ -e /etc/arch-release ] || fail "this system does not look like the o1s rootfs"
  # ~2.5 GiB runtime + image, ~0.5 GiB GApps, plus pacman's download cache.
  NEED=$(( GAPPS ? 5 : 4 ))
  FREE=$(df -BG --output=avail / | tail -1 | tr -dc 0-9)
  [ "$FREE" -ge "$NEED" ] || fail "only ${FREE} GiB free on /, need about ${NEED} GiB: grow the root disk first (docs/WSL.md, tools/grow-image.sh)"
  [ "$FREE" -ge 20 ] || echo "add-droidloom: note: ${FREE} GiB free; Android app data wants about 20 GiB more over time"
  MNT=""
else
OVL=$ROOT/artifacts/tether-overlay.qcow2
# The tethered overlay records the phone's changes on top of this image's
# blocks; changing the image underneath it corrupts what the phone sees.
[ "$IMG" -ef "$ROOT/artifacts/rootfs-o1s.img" ] && [ -e "$OVL" ] && \
  fail "$OVL exists: stop tether-root.sh and delete the overlay first (the phone's changes in it, e.g. the SSH key, are lost), or run it on the phone with tools/addon-on-phone.sh"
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
fi

# Refresh the kernel modules from the latest tools/build.sh run (the Rust
# Binder kernel), so the image matches the boot image that gets flashed.
MODROOT=${MODROOT:-$ROOT/artifacts/modroot}
if [ "$LIVE" != 1 ] && [ -d "$MODROOT/lib/modules" ]; then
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
INST="pacman -Syu --noconfirm --needed $PKGS && pacman -Scc --noconfirm >/dev/null"
if [ "$LIVE" = 1 ]; then /bin/bash -euo pipefail -c "$INST"
else
  # arch-chroot binds the host's /run, so on a host booted with systemd
  # (WSL included) Droidloom's upgrade hook sees /run/systemd/system, tries
  # to stop droidloomd with systemctl (ignored in a chroot) and then refuses.
  # A private, empty /run makes the hook treat it as the offline image it is.
  arch-chroot "$MNT" unshare --mount --propagation private /bin/bash -euo pipefail -c \
    "mount -t tmpfs -o nosuid,nodev,mode=0755 run /run && $INST"
fi

# Start the runtime with the user session on the phone (first start still
# needs the user's `droidloomctl start` for the polkit prompt).
U=$(awk -F: '$3==1000{print $1}' "$MNT/etc/passwd")
echo "== installed for user ${U:-?}. On the phone, in Console: droidloomctl start"
df -h "${MNT:-/}" | tail -1
