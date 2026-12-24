#!/bin/bash
# test-android-chroot.sh - run the o1s rootfs on the real phone, inside
# Lineage, as a chroot (adb root, userdebug build). Phosh runs headless
# (software rendering, Lineage's kernel has the vendor Mali driver, not
# panfrost) and is shown on the PC over VNC through adb forward.
#
# This tests the OS and apps at native ARM speed on the S21's CPU/RAM. It
# does NOT test our mainline kernel, display, GPU, touch or Wi-Fi drivers.
#
# Touches only /data/local/o1s-test on the phone. No partition is written.
#
#   tools/test-android-chroot.sh push    shrink a copy of the image and push it
#   tools/test-android-chroot.sh start   mount, chroot, start phoc+phosh+wayvnc
#   tools/test-android-chroot.sh takeover  pause Android's UI and run Denial
#                                        on the phone's own screen and touch
#   tools/test-android-chroot.sh restore   reboot the phone back to Android
#   tools/test-android-chroot.sh shell   interactive shell inside the chroot
#   tools/test-android-chroot.sh stop    stop everything and unmount
#   tools/test-android-chroot.sh clean   stop and delete /data/local/o1s-test
#
# View: a VNC viewer on localhost:5900 (e.g. vncviewer localhost:5900).
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
IMG=${IMG:-$ROOT/artifacts/rootfs-o1s.img}
D=/data/local/o1s-test
M=$D/root
fail() { echo "test-android-chroot: $*" >&2; exit 1; }
A() { adb shell "$@"; }

command -v adb >/dev/null || fail "adb missing"
[ "$(adb get-state 2>/dev/null)" = device ] || fail "no phone on adb"
[ "$(A id -u | tr -d '\r')" = 0 ] || { adb root >/dev/null; sleep 2; }
[ "$(A id -u | tr -d '\r')" = 0 ] || fail "adb is not root (enable Rooted debugging)"
[ "$(A getprop ro.product.device | tr -d '\r')" = o1s ] || fail "connected device is not an o1s"

mount_chroot() {
  A "[ -f $D/rootfs.img ]" || fail "run '$0 push' first"
  A "chcon u:object_r:shell_data_file:s0 $D/rootfs.img"
  A 'mkdir -p '$M'; mountpoint -q '$M' || { L=$(losetup -f) && losetup $L '$D'/rootfs.img && mount -t ext4 -o noatime $L '$M'; }' \
    || fail "mounting the image failed (see adb shell dmesg)"
  for p in dev dev/pts proc sys; do A "mountpoint -q $M/$p || mount --bind /$p $M/$p"; done
  # Android's /dev has no /dev/shm; wlroots/GTK need it for shared buffers.
  A "mkdir -p $M/dev/shm; mountpoint -q $M/dev/shm || mount -t tmpfs -o mode=1777 tmpfs $M/dev/shm"
  A "mountpoint -q $M/tmp || mount -t tmpfs tmpfs $M/tmp; mkdir -p $M/run && (mountpoint -q $M/run || mount -t tmpfs tmpfs $M/run)"
  # The image's resolv.conf links to systemd-resolved's runtime file, which
  # does not exist in the chroot; use a plain file in this test copy.
  A "rm -f $M/etc/resolv.conf; echo 'nameserver 1.1.1.1' > $M/etc/resolv.conf"
  # The desktop user: the first regular account with a home under /home.
  U=$(A "chroot $M /usr/bin/awk -F: '\$3>=1000 && \$3<60000 && \$6 ~ /^\\/home\\// {print \$1; exit}' /etc/passwd" | tr -d '\r')
  [ -n "$U" ] || fail "no desktop user in the image"
}

case "${1:-}" in
push)
  [ -f "$IMG" ] || fail "missing $IMG"
  T=$(mktemp -d "$ROOT/artifacts/chroot-push.XXXXXX"); trap 'rm -rf "$T"' EXIT
  echo "== shrinking a copy of the image (the original is untouched)"
  cp --sparse=always "$IMG" "$T/rootfs.img"
  e2fsck -fy "$T/rootfs.img" >/dev/null || [ $? -le 1 ]
  resize2fs -M "$T/rootfs.img" >/dev/null
  # 1 GiB of headroom for logs, caches and apps installed while testing.
  SZ=$(( $(stat -c %s "$T/rootfs.img") + 1024*1024*1024 ))
  truncate -s "$SZ" "$T/rootfs.img"; resize2fs "$T/rootfs.img" >/dev/null
  FREE=$(A df -k /data | awk 'NR==2{print $4}' | tr -d '\r')
  [ $(( FREE * 1024 )) -gt $(( SZ + 2*1024*1024*1024 )) ] || fail "not enough free space on /data"
  A mkdir -p $D
  echo "== pushing $(( SZ / 1024 / 1024 )) MiB to $D/rootfs.img"
  adb push "$T/rootfs.img" $D/rootfs.img
  # SELinux: the kernel's loop driver may not read system_data_file, the
  # default label under /data/local; shell_data_file is readable.
  A chcon u:object_r:shell_data_file:s0 $D/rootfs.img
  ;;
start)
  mount_chroot
  echo "== starting phoc (headless) + phosh + wayvnc as $U"
  H=$(mktemp); trap 'rm -f "$H"' EXIT
  cat > "$H" <<'SESSION'
#!/bin/sh
# Runs inside the chroot as root: system dbus, then the user's Phosh session.
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin
export HOME=/root LANG=C.UTF-8
U=$1
UID_=$(id -u "$U")
# Same logical size as the S21 panel (1080x2400 @ 2.5 = 432x960) at half the
# pixels, so the VNC window fits a 1080p laptop screen.
O1S_VNC_MODE=${O1S_VNC_MODE:-540x1200}
O1S_VNC_SCALE=${O1S_VNC_SCALE:-1.25}
mkdir -p /run/user/$UID_ /run/dbus
chown "$U:$U" /run/user/$UID_; chmod 700 /run/user/$UID_
[ -e /run/dbus/system_bus_socket ] || dbus-daemon --system --fork
cat > /tmp/o1s-session-user.sh <<USER
#!/bin/sh
export PATH=/usr/local/bin:/usr/bin:/bin HOME=/home/$U LANG=C.UTF-8
export XDG_RUNTIME_DIR=/run/user/$UID_ XDG_CURRENT_DESKTOP=Phosh:GNOME XDG_SESSION_TYPE=wayland
export WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_HEADLESS_OUTPUTS=1
# localhost only, no auth (-C /dev/null skips the image config): the PC
# reaches it through adb forward over USB, never over Wi-Fi.
# Give the headless output the S21 panel's size and scale up front: left at
# the small default, phosh's bars + the OSK leave app windows a negative
# height and phoc aborts (wlr_xdg_toplevel_set_size assertion).
{ cat /etc/phosh/phoc.ini; printf '\n[output:HEADLESS-1]\nmode = ${O1S_VNC_MODE}\nscale = ${O1S_VNC_SCALE}\n'; } > /tmp/phoc-chroot.ini
exec dbus-run-session -- phoc -C /tmp/phoc-chroot.ini -E 'sh -c "wlr-randr --output HEADLESS-1 --custom-mode ${O1S_VNC_MODE} --scale ${O1S_VNC_SCALE} >/tmp/wlr-randr.log 2>&1; wayvnc -C /dev/null 127.0.0.1 5900 & squeekboard & exec /usr/lib/phosh/phosh"'
USER
chmod 755 /tmp/o1s-session-user.sh
setsid su "$U" -s /bin/sh -c /tmp/o1s-session-user.sh </dev/null >/tmp/o1s-session.log 2>&1 &
SESSION
  adb push "$H" $D/o1s-chroot-session >/dev/null
  A "cp $D/o1s-chroot-session $M/usr/local/bin/o1s-chroot-session && chmod 755 $M/usr/local/bin/o1s-chroot-session"
  A "chroot $M /usr/bin/env -i /bin/sh /usr/local/bin/o1s-chroot-session $U"
  adb forward tcp:5900 tcp:5900 >/dev/null
  echo "== up. view with a VNC viewer on localhost:5900; log: $0 shell, then cat /tmp/o1s-session.log"
  ;;
takeover)
  # Denial on the real panel and touchscreen through Lineage's own display
  # driver. Lineage's kernel has Samsung's Mali driver, not panfrost, so Mesa
  # renders in software: this tests the shell, not our kernel or the GPU.
  # Nothing is written to any partition; "restore" (a reboot) undoes it.
  # Denial (like every wlroots/Smithay compositor) needs DRM/KMS. Samsung's
  # Lineage kernel drives the panel through decon fbdev (/dev/graphics/fb*)
  # and exposes no /dev/dri card, so this cannot work there.
  A "ls /dev/dri/card* >/dev/null 2>&1" || fail "this kernel has no DRM/KMS display (/dev/dri); Denial can only run on the flashed mainline kernel"
  mount_chroot
  A "[ -x $M/usr/bin/denial-session ]" || fail "Denial is not in the pushed image (tools/add-denial.sh, then push again)"
  echo "== pausing Android's UI (zygote, SurfaceFlinger, hardware composer)"
  A 'stop; for s in $(getprop | sed -n "s/^\[init\.svc\.\([^]]*composer[^]]*\)\].*/\1/p"); do stop $s; done; sleep 2'
  H=$(mktemp); trap 'rm -f "$H"' EXIT
  cat > "$H" <<'TAKEOVER'
#!/bin/sh
# Runs inside the chroot as root.
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin LANG=C.UTF-8
U=$1; UID_=$(id -u "$U")
mkdir -p /run/user/$UID_ /run/dbus /run/udev /etc/udev/rules.d
chown "$U:$U" /run/user/$UID_; chmod 700 /run/user/$UID_
[ -e /run/dbus/system_bus_socket ] || dbus-daemon --system --fork
# udev only for libinput/DRM enumeration. Never rename or reconfigure
# Android's network interfaces or touch its device permissions beyond input.
for r in 80-net-setup-link.rules 99-systemd.rules 75-net-description.rules 80-drivers.rules; do
  ln -sf /dev/null /etc/udev/rules.d/$r
done
/usr/lib/systemd/systemd-udevd --daemon --resolve-names=never
udevadm trigger --action=add --subsystem-match=input --subsystem-match=drm
udevadm settle --timeout=10
# Seat for DRM master and evdev access without logind.
seatd -g video >/tmp/seatd.log 2>&1 &
for i in 1 2 3 4 5 6 7 8 9 10; do [ -S /run/seatd.sock ] && break; sleep 0.5; done
chmod 666 /run/seatd.sock
card=
for c in /sys/class/drm/card[0-9]*-DSI-*; do [ -e "$c" ] && { card=${c##*/}; card=${card%%-*}; break; }; done
[ -n "$card" ] || card=card0
echo "panel on /dev/dri/$card" > /tmp/o1s-takeover.log
ls /sys/class/drm >> /tmp/o1s-takeover.log
cat > /tmp/o1s-denial-user.sh <<USER
#!/bin/sh
export PATH=/usr/local/bin:/usr/bin:/bin HOME=/home/$U LANG=C.UTF-8
export XDG_RUNTIME_DIR=/run/user/$UID_ XDG_SESSION_TYPE=wayland
export LIBSEAT_BACKEND=seatd DENIAL_DRM_DEVICE=/dev/dri/$card LIBGL_ALWAYS_SOFTWARE=1
exec dbus-run-session -- denial-session --start-locked
USER
chmod 755 /tmp/o1s-denial-user.sh
setsid su "$U" -s /bin/sh -c /tmp/o1s-denial-user.sh </dev/null >>/tmp/o1s-takeover.log 2>&1 &
TAKEOVER
  adb push "$H" $D/o1s-takeover >/dev/null
  A "cp $D/o1s-takeover $M/usr/local/bin/o1s-takeover && chmod 755 $M/usr/local/bin/o1s-takeover"
  A "chroot $M /usr/bin/env -i /bin/sh /usr/local/bin/o1s-takeover $U"
  echo "== Denial should appear on the phone's screen in a few seconds (PIN lock screen)."
  echo "   log: adb shell cat $M/tmp/o1s-takeover.log"
  echo "   back to Android: $0 restore   (or hold Power + Volume down to force a reboot)"
  ;;
restore)
  echo "== rebooting the phone back to Android (the test image stays in $D)"
  adb reboot
  ;;
shell)
  adb shell -t "chroot $M /usr/bin/env -i TERM=xterm-256color PATH=/usr/local/bin:/usr/bin:/bin /bin/bash -l"
  ;;
stop|clean)
  # Exact names: pkill -f would also match (and kill) this adb shell itself.
  A "pkill -x wayvnc; pkill -x squeekboard; pkill -x phosh; pkill -x phoc; pkill -x dbus-run-session; pkill -x dbus-daemon" 2>/dev/null || true
  sleep 1
  for p in run tmp sys proc dev/shm dev/pts dev ""; do A "mountpoint -q $M/$p && umount $M/$p" 2>/dev/null || true; done
  A 'for l in $(losetup -a | grep o1s-test | cut -d: -f1); do losetup -d $l; done' 2>/dev/null || true
  adb forward --remove tcp:5900 2>/dev/null || true
  if [ "$1" = clean ]; then A "mountpoint -q $M || rm -rf $D"; echo "== removed $D"; fi
  ;;
*)
  sed -n '2,20p' "$0"; exit 1;;
esac
