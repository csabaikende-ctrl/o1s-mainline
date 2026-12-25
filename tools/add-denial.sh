#!/bin/bash
# add-denial.sh - make Denial Mobile (https://github.com/denialwm/denial) the
# phone's shell in a finished artifacts/rootfs-o1s.img, with Phosh kept as the
# automatic fallback and as the shell in QEMU.
#
# Only Denial's signed [denial] repository is added (denial +
# denial-flutter-engine). [denial-phone] / Phonewave is deliberately NOT used:
# it replaces NetworkManager, bluez and ffmpeg with its own builds, targets
# Qualcomm/MediaTek phones, and phonewave-boot rewrites the kernel/boot
# partition from Denial's list, which would replace this port's boot image.
#
# Shell choice at boot (/etc/o1s-shell: auto | denial | phosh, default auto;
# o1s.shell= on the kernel command line overrides it):
#   auto   - Denial on the S21's device tree, Phosh anywhere else (QEMU)
#   Denial failing 3 times within 2 minutes falls back to Phosh for that boot.
#
# Needs root, qemu-user-static binfmt, arch-install-scripts and gpg.
# Usage: sudo tools/add-denial.sh        (IMG=artifacts/rootfs-o1s.img)
#
# LIVE=1: run on the phone itself and change its running root filesystem
# instead of an image (native ARM, much faster than emulation; on a tethered
# boot the changes land in the overlay). tools/addon-on-phone.sh does this
# over SSH. Reboot the phone afterwards to start Denial.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
IMG=${IMG:-$ROOT/artifacts/rootfs-o1s.img}
FPR=AE4108FA5E91E26BE0EE331E0F5B3AD16E023091
KEY_URL=https://packages.denialwm.org/denial-repo-key.asc

fail() { echo "add-denial: $*" >&2; exit 1; }
LIVE=${LIVE:-0}
[ "$(id -u)" = 0 ] || fail "run as root (sudo)"
command -v gpg >/dev/null || fail "gpg missing"
if [ "$LIVE" = 1 ]; then
  [ "$(uname -m)" = aarch64 ] || fail "LIVE=1 runs on the phone, not on the build PC"
else
  OVL=$ROOT/artifacts/tether-overlay.qcow2
  # The tethered overlay records the phone's changes on top of this image's
  # blocks; changing the image underneath it corrupts what the phone sees.
  [ "$IMG" -ef "$ROOT/artifacts/rootfs-o1s.img" ] && [ -e "$OVL" ] && \
    fail "$OVL exists: stop tether-root.sh and delete the overlay first (the phone's changes in it, e.g. the SSH key, are lost), or run it on the phone with tools/addon-on-phone.sh"
  [ -f "$IMG" ] || fail "missing $IMG (run tools/build-rootfs.sh first)"
  command -v arch-chroot >/dev/null || fail "arch-chroot missing"
  [ -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ] || fail "no qemu-aarch64 binfmt handler"
fi

W=$(mktemp -d /tmp/o1s-denial.XXXXXX)
MNT=$W/mnt; mkdir -p "$MNT"
LOOP=""
cleanup() { set +e; [ "$LIVE" = 1 ] || umount -R "$MNT" 2>/dev/null; [ -n "$LOOP" ] && losetup -d "$LOOP"; rm -rf "$W"; }
trap cleanup EXIT

echo "== fetching and pinning Denial's release key"
curl --proto '=https' --tlsv1.2 -fsSL -o "$W/denial-repo-key.asc" "$KEY_URL"
GOT=$(gpg --batch --show-keys --with-colons "$W/denial-repo-key.asc" | awk -F: '$1=="fpr"{print toupper($10); exit}')
[ "$GOT" = "$FPR" ] || fail "key fingerprint mismatch: got $GOT, want $FPR"

if [ "$LIVE" = 1 ]; then
  R=""
  [ -f /usr/bin/phosh-session ] || fail "this system is not the o1s Phosh rootfs"
  ch() { /bin/bash -euo pipefail -c "$1"; }
else
  e2fsck -fy "$IMG" >/dev/null || [ $? -le 1 ] || fail "e2fsck failed on $IMG"
  LOOP=$(losetup --find --show "$IMG")
  mount "$LOOP" "$MNT"
  R=$MNT
  [ -f "$R/usr/bin/phosh-session" ] || fail "$IMG is not the o1s Phosh rootfs"
  ch() { arch-chroot "$R" /bin/bash -euo pipefail -c "$1"; }
fi

install -m644 "$W/denial-repo-key.asc" "$R/root/denial-repo-key.asc"
ch "pacman-key --add /root/denial-repo-key.asc >/dev/null && pacman-key --lsign-key $FPR >/dev/null && rm /root/denial-repo-key.asc"
if ! grep -q '^\[denial\]' "$R/etc/pacman.conf"; then
  cat >> "$R/etc/pacman.conf" <<'EOF'

# Denial (denialwm/denial), signed by AE4108FA5E91E26BE0EE331E0F5B3AD16E023091.
# [denial-phone] is intentionally absent (see tools/add-denial.sh).
[denial]
SigLevel = Required TrustedOnly
Server = https://packages.denialwm.org/arch/$arch
EOF
fi

echo "== installing Denial (GLES on panfrost; panfrost Vulkan, never lavapipe)"
# vulkan-panfrost satisfies denial's vulkan-driver dependency; installing the
# software Vulkan driver instead could make Stagecraft render on the CPU.
ch "pacman -Syu --noconfirm --needed denial denial-flutter-engine vulkan-panfrost gnome-backgrounds fastfetch"
ch "pacman -Q vulkan-swrast >/dev/null 2>&1 && pacman -Rdd --noconfirm vulkan-swrast || true"

U=$(awk -F: '$3>=1000 && $3<60000 && $6 ~ /^\/home\// {print $1; exit}' "$R/etc/passwd")
[ -n "$U" ] || fail "no desktop user in the image"
ch "getent group render >/dev/null && usermod -aG render '$U' || true"

echo "== shell selection, devices and units"
[ -f "$R/etc/o1s-shell" ] || printf 'auto\n' > "$R/etc/o1s-shell"

# One device helper for both shells: scanout card (connector, DSI first) for
# KMS, panfrost's render node for drawing when present.
cat > "$R/usr/local/bin/o1s-kms-env" <<'KE'
#!/bin/sh
# Writes /run/o1s-kms.env: WLR_DRM_DEVICES for phoc, DENIAL_DRM_DEVICE and
# DENIAL_RENDER_DEVICE for Denial. Waits up to 30 s for the panel to probe.
out=/run/o1s-kms.env
card=
i=0
while [ $i -lt 30 ] && [ -z "$card" ]; do
  for pref in DSI ''; do
    for c in /sys/class/drm/card[0-9]*-${pref}*; do
      [ -e "$c" ] || continue
      card=${c##*/}; card=${card%%-*}; break 2
    done
  done
  [ -n "$card" ] || { i=$((i + 1)); sleep 1; }
done
render=
for r in /sys/class/drm/renderD*; do
  [ -e "$r/device/driver" ] || continue
  case "$(basename "$(readlink -f "$r/device/driver")")" in
    panfrost|panthor) render=/dev/dri/${r##*/}; break;;
  esac
done
{
  [ -n "$card" ] && printf 'WLR_DRM_DEVICES=/dev/dri/%s\nDENIAL_DRM_DEVICE=/dev/dri/%s\n' "$card" "$card"
  [ -n "$render" ] && printf 'DENIAL_RENDER_DEVICE=%s\n' "$render"
} > "$out"
exit 0
KE
chmod 755 "$R/usr/local/bin/o1s-kms-env"

cat > "$R/usr/local/bin/o1s-shell-is" <<'SI'
#!/bin/sh
# o1s-shell-is denial|phosh: exit 0 if that shell should run on this boot.
want=$(tr -d ' \n' < /etc/o1s-shell 2>/dev/null); want=${want:-auto}
# o1s.shell=denial|phosh on the kernel command line overrides (QEMU tests).
for a in $(cat /proc/cmdline); do case "$a" in o1s.shell=*) want=${a#o1s.shell=};; esac; done
if [ "$want" = auto ]; then
  if [ -e /run/o1s-denial-failed ]; then want=phosh
  elif tr '\0' '\n' < /proc/device-tree/compatible 2>/dev/null | grep -qx 'samsung,o1s' \
       && [ -x /usr/bin/denial-session ]; then want=denial
  else want=phosh
  fi
fi
[ "$want" = "$1" ]
SI
chmod 755 "$R/usr/local/bin/o1s-shell-is"

# Phosh: only when chosen; the fallback unit starts it directly.
mkdir -p "$R/etc/systemd/system/phosh.service.d"
cat > "$R/etc/systemd/system/phosh.service.d/20-o1s-shell.conf" <<'PD'
[Service]
ExecCondition=/usr/local/bin/o1s-shell-is phosh
PD

cat > "$R/etc/systemd/system/denial-o1s.service" <<DS
[Unit]
Description=Denial Mobile shell (autologin of $U, starts on the lock screen)
Requires=systemd-user-sessions.service
After=systemd-user-sessions.service dbus.socket systemd-udev-settle.service
Wants=dbus.socket
# Not "Conflicts=phosh.service": both units are pulled in by graphical.target,
# and a conflict makes systemd drop Phosh's start job, so when this unit then
# skips itself (ExecCondition, e.g. in QEMU or with /etc/o1s-shell = phosh) no
# shell starts at all. o1s-shell-is already lets only one of them run.
Conflicts=getty@tty7.service
Before=graphical.target
StartLimitIntervalSec=120
StartLimitBurst=3
OnFailure=o1s-shell-fallback.service

[Service]
Type=simple
ExecCondition=/usr/local/bin/o1s-shell-is denial
User=$U
WorkingDirectory=~
PAMName=login
TTYPath=/dev/tty7
TTYReset=yes
TTYVHangup=yes
TTYVTDisallocate=yes
StandardInput=tty-fail
StandardOutput=journal
StandardError=journal
UtmpIdentifier=tty7
UtmpMode=user
Environment=XDG_SESSION_TYPE=wayland
# The mobile shell is chosen by this profile, not by the panel name (Phonewave
# normally sets it); without it Denial runs its desktop shell on the phone.
Environment=DENIAL_SHELL_PROFILE=mobile
ExecStartPre=+/usr/local/bin/o1s-kms-env
EnvironmentFile=-/run/o1s-kms.env
ExecStartPre=+/usr/bin/chvt 7
# Autologin, so Denial must close its own security gate before Flutter
# starts: the PIN lock screen is the first thing shown (SESSION_STARTUP.md).
ExecStart=/usr/bin/denial-session --start-locked
Restart=on-failure
RestartSec=3

[Install]
WantedBy=graphical.target
DS

cat > "$R/etc/systemd/system/o1s-shell-fallback.service" <<'FB'
[Unit]
Description=Fall back to Phosh after Denial failed to start

[Service]
Type=oneshot
ExecStart=/usr/bin/touch /run/o1s-denial-failed
ExecStart=/usr/bin/systemctl --no-block start phosh.service
FB

# Pick the shell once, before either starts, without holding tty7
# (shell-fix/shell-select-payload.sh explains the race it fixes).
bash "$(dirname "$0")/shell-fix/shell-select-payload.sh" "${R:-/}"
ch "systemctl enable denial-o1s.service phosh.service"
ch "pacman -Scc --noconfirm >/dev/null"
echo "== done: Denial Mobile on the S21, Phosh in QEMU and as fallback"
echo "   switch: echo phosh | sudo tee /etc/o1s-shell (or denial / auto), then reboot"
df -h "${R:-/}" | tail -1
[ "$LIVE" = 1 ] && echo "   reboot the phone to start Denial"
true
