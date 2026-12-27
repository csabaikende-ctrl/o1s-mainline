#!/bin/bash
# merge-native-image.sh - turn the tethered phone's current state (base image
# + tether overlay) into a standalone root image for the native dual boot:
#   artifacts/native/rootfs.img  (+ recovery-o1s-native.img, SHA256SUMS)
#
# Only READS rootfs-o1s.img and tether-overlay.qcow2. No root needed.
# Steps: flatten the overlay, check the filesystem, install the current
# o1s-growfs unit (from tools/build-rootfs.sh), check that the recent add-ons
# are present, shrink to data + 2 GiB (the helper app grows it on install).
# The previous native/rootfs.img is kept as rootfs.img.prev.
#
# Stop tools/tether-root.sh first (power the phone off): a live overlay can
# change while it is copied.
#
# The result is PERSONAL (Wi-Fi, keys, accounts). For sharing, run
# tools/make-release-image.sh on it afterwards.
#
# Other images: IMG=<root image> OVL=<its tether overlay>, e.g.
#   IMG=artifacts/full/rootfs-o1s.img OVL=artifacts/full/tether-overlay.qcow2
# (the same names tools/tether-root.sh takes).
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
A=$ROOT/artifacts
BASE=$(realpath -m "${IMG:-$A/rootfs-o1s.img}")
OVL=$(realpath -m "${OVL:-${BASE%/*}/tether-overlay.qcow2}")
OUT=${NATIVE_OUT:-$A/native}
WORK=$OUT/rootfs-work.img
fail() { echo "merge-native-image: $*" >&2; exit 1; }
warn() { echo "  WARNING: $*"; }

for t in qemu-img e2fsck resize2fs dumpe2fs debugfs; do command -v $t >/dev/null || fail "$t missing"; done
[ -f "$BASE" ] || fail "missing $BASE"
# Without a tether overlay (a fresh build that was never booted tethered)
# the base image alone becomes the native image.
NO_OVL=0
[ -f "$OVL" ] || { NO_OVL=1; echo "  no tether overlay: using $BASE as it is"; }
if pgrep -f "qemu-nbd.*$(basename "$OVL")" >/dev/null || pgrep -f tether-root.sh >/dev/null; then
  fail "the tether is running: power the phone off and stop tether-root.sh first"
fi
[ -f "$A/recovery-o1s-native.img" ] || fail "missing $A/recovery-o1s-native.img (O1S_ROOT=data tools/build-recovery.sh)"
grep -aq "o1s.dualboot=1" "$A/recovery-o1s-native.img" || fail "recovery-o1s-native.img lacks the dual-boot marker"
mkdir -p "$OUT"
SRC=$OVL; [ $NO_OVL = 1 ] && SRC=$BASE
NEED=$(qemu-img info -U --output=json "$SRC" | python3 -I -c 'import json,sys;print(json.load(sys.stdin)["virtual-size"])')
FREE=$(df -B1 --output=avail "$OUT" | tail -1)
[ "$FREE" -gt $((NEED + 4*1024*1024*1024)) ] || fail "not enough free space in $OUT (need about $((NEED/1073741824 + 4)) GiB)"

echo "== flatten base + overlay"
rm -f "$WORK"
if [ $NO_OVL = 1 ]; then
  cp --sparse=always "$BASE" "$WORK"
else
  qemu-img convert -U -p -f qcow2 -O raw -S 64k "$OVL" "$WORK"
fi

echo "== filesystem check"
set +e; e2fsck -fy "$WORK" >"$OUT/e2fsck.log" 2>&1; rc=$?; set -e
[ $rc -le 1 ] || { tail -5 "$OUT/e2fsck.log"; fail "e2fsck exit $rc (log: $OUT/e2fsck.log)"; }
[ $rc = 1 ] && echo "  e2fsck fixed small issues (log: $OUT/e2fsck.log)"

echo "== current o1s-growfs unit"
UNIT=$(mktemp); trap 'rm -f "$UNIT"' EXIT
sed -n "/^cat > \$R\/etc\/systemd\/system\/o1s-growfs.service <<'GR'$/,/^GR$/p" "$ROOT/tools/build-rootfs.sh" | sed '1d;$d' > "$UNIT"
grep -q 'grow-on-boot' "$UNIT" || fail "could not read the o1s-growfs unit from build-rootfs.sh"
debugfs -w -f - "$WORK" >/dev/null 2>&1 <<EOF
rm /etc/systemd/system/o1s-growfs.service
write $UNIT /etc/systemd/system/o1s-growfs.service
sif /etc/systemd/system/o1s-growfs.service uid 0
sif /etc/systemd/system/o1s-growfs.service gid 0
sif /etc/systemd/system/o1s-growfs.service mode 0100644
EOF
debugfs -R 'cat /etc/systemd/system/o1s-growfs.service' "$WORK" 2>/dev/null | cmp -s - "$UNIT" || fail "writing the growfs unit failed"
debugfs -R 'stat /etc/systemd/system/multi-user.target.wants/o1s-growfs.service' "$WORK" 2>/dev/null | grep -q Inode || warn "o1s-growfs is not enabled"

echo "== shell unit fix (Phosh was never started when chosen)"
DU=$(mktemp); trap 'rm -f "$UNIT" "$DU"' EXIT
debugfs -R 'cat /etc/systemd/system/denial-o1s.service' "$WORK" 2>/dev/null > "$DU" || true
if grep -q '^Conflicts=getty@tty7.service phosh.service$' "$DU"; then
  sed -i 's/^Conflicts=getty@tty7.service phosh.service$/Conflicts=getty@tty7.service/' "$DU"
  debugfs -w -f - "$WORK" >/dev/null 2>&1 <<EOF
rm /etc/systemd/system/denial-o1s.service
write $DU /etc/systemd/system/denial-o1s.service
sif /etc/systemd/system/denial-o1s.service uid 0
sif /etc/systemd/system/denial-o1s.service gid 0
sif /etc/systemd/system/denial-o1s.service mode 0100644
EOF
  debugfs -R 'cat /etc/systemd/system/denial-o1s.service' "$WORK" 2>/dev/null | cmp -s - "$DU" || fail "rewriting denial-o1s.service failed"
  echo "  fixed"
else
  echo "  not needed"
fi

echo "== add-ons (install them on the phone, then merge again, if any are missing)"
has() { debugfs -R "stat $1" "$WORK" 2>/dev/null | grep -q Inode; }
while IFS='|' read -r path what how; do
  if has "$path"; then echo "  ok   $what"; else warn "$what missing ($how)"; fi
done <<'LIST'
/sbin/init|systemd|-
/opt/mesa-g78/lib/libEGL_mesa.so.0|G78 Mesa|tools/add-mesa-g78.sh
/opt/mesa-g78/lib/libGLX_mesa.so.0|G78 Mesa X11/GLX|tools/mesa-g78-x11.sh
/opt/panvk-v9/lib/libvulkan_panfrost.so|PanVK Vulkan|tools/build-panvk-v9.sh
/usr/local/bin/o1s-thermald|thermal throttling|tools/install-thermald.sh
/usr/local/bin/o1s-autobrightness|Auto brightness app|tools/autobrightness/install-autobrightness.sh
/usr/local/bin/o1s-reboot|Reboot to Android app|tools/reboot-android/install-reboot-android.sh
/usr/bin/lsof|lsof (Steam needs it)|pacman -S lsof
LIST
for p in /home/user/mesa-g78-x11 /opt/mesa-g78.prev /home/user/.cache/o1s-fexroot; do
  has "$p" && warn "$p still in the image (build leftovers: delete on the phone to save space)"
done

echo "== shrink to data + 2 GiB"
BS=$(dumpe2fs -h "$WORK" 2>/dev/null | awk -F': *' '/^Block size/{print $2}')
MIN=$(resize2fs -P "$WORK" 2>/dev/null | awk -F': ' '/minimum/{print $2}')
[ -n "$BS" ] && [ -n "$MIN" ] || fail "could not read the filesystem size"
G=1073741824; T=$(( (MIN*BS + 2*G + G - 1) / G ))
resize2fs "$WORK" $((T*G/BS)) >/dev/null 2>&1 || fail "resize2fs failed"
truncate -s $((T*G)) "$WORK"
e2fsck -fn "$WORK" >/dev/null 2>&1 || fail "final filesystem check failed"
echo "  ${T} GiB"

echo "== publish"
[ -f "$OUT/rootfs.img" ] && mv -f "$OUT/rootfs.img" "$OUT/rootfs.img.prev"
mv "$WORK" "$OUT/rootfs.img"
cp "$A/recovery-o1s-native.img" "$OUT/"
(cd "$OUT" && sha256sum rootfs.img recovery-o1s-native.img > SHA256SUMS && cat SHA256SUMS)
echo "done: $OUT/rootfs.img (PERSONAL: do not share; old one kept as rootfs.img.prev)"
cat <<EOF

To the phone (Android running, USB debugging on):
  adb push "$OUT/rootfs.img" "$OUT/recovery-o1s-native.img" /sdcard/Download/
Free space needed on the phone: about $((2*T + 1)) GiB while installing (the
app copies rootfs.img into its own folder, then you can delete the one in
Download). Then in the S21 Linux Helper app: Install Linux (pick rootfs.img
and the storage size), Flash Linux kernel (pick recovery-o1s-native.img),
Quickboot to Linux.
EOF
