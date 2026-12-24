#!/bin/bash
# test-qemu.sh - boot the o1s rootfs image in QEMU on a PC to try the OS:
# Phosh, apps, settings, packages, services. Uses Arch's generic
# linux-aarch64 kernel from the image (virtio drivers), NOT our mainline
# o1s kernel, so it says nothing about the S21's own hardware drivers.
#
# The image is opened with snapshot=on: nothing written during the test is
# kept, the image you flash stays untouched.
#
# Needs: qemu-system-aarch64 (Arch: qemu-system-aarch64), e2fsprogs (debugfs).
# No root needed.
#
# Usage: tools/test-qemu.sh [image]      (default artifacts/rootfs-o1s.img)
#   QEMU_SMP=4 QEMU_MEM=4096 QEMU_RES=540x1200 QEMU_DISPLAY=gtk
#   QEMU_SHELL=denial|phosh  which shell to start (default: the image's auto
#                            choice, i.e. Phosh outside the phone)
#   QEMU_GL=1                virgl: the guest draws with this PC's GPU
#                            (needs qemu-hw-display-virtio-gpu-pci-gl, qemu-ui-opengl)
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
IMG=${1:-$ROOT/artifacts/rootfs-o1s.img}
SMP=${QEMU_SMP:-4}
MEM=${QEMU_MEM:-4096}
RES=${QEMU_RES:-540x1200}  # S21 aspect (9:20), fits a 1080p laptop screen
# gtk needs Arch's qemu-ui-gtk; without it, serve the screen over VNC on
# localhost:5901 (vncviewer localhost:5901) - only reachable from this PC.
if [ -z "${QEMU_DISPLAY:-}" ]; then
  if qemu-system-aarch64 -display help 2>/dev/null | grep -qx gtk; then QEMU_DISPLAY=gtk; else QEMU_DISPLAY=vnc; fi
fi
DISPLAY_BACKEND=$QEMU_DISPLAY
GPUDEV=virtio-gpu-pci; GLOPT=
if [ "${QEMU_GL:-0}" = 1 ]; then
  qemu-system-aarch64 -machine virt -device help 2>/dev/null | grep -q '"virtio-gpu-gl-pci"' \
    || fail "QEMU_GL=1 needs virtio-gpu-gl-pci (pacman -S qemu-hw-display-virtio-gpu-gl qemu-hw-display-virtio-gpu-pci-gl qemu-ui-opengl)"
  [ "$DISPLAY_BACKEND" = gtk ] || fail "QEMU_GL=1 needs the gtk display"
  GPUDEV=virtio-gpu-gl-pci; GLOPT=",gl=on"
fi

fail() { echo "test-qemu: $*" >&2; exit 1; }
[ -f "$IMG" ] || fail "missing $IMG (run tools/build-rootfs.sh)"
command -v qemu-system-aarch64 >/dev/null || fail "qemu-system-aarch64 missing (pacman -S qemu-system-aarch64)"
command -v debugfs >/dev/null || fail "debugfs missing (e2fsprogs)"
qemu-system-aarch64 -machine virt -device help 2>/dev/null | grep -q '"virtio-gpu-pci"' \
  || fail "virtio-gpu-pci missing (Arch: pacman -S qemu-hw-display-virtio-gpu qemu-hw-display-virtio-gpu-pci)"

W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
# Pull Arch's generic kernel + initramfs out of the image without mounting it.
for f in Image initramfs-linux.img; do
  debugfs -R "dump /boot/$f $W/$f" "$IMG" >/dev/null 2>&1 || true
  [ -s "$W/$f" ] || fail "/boot/$f not found in the image (linux-aarch64 not installed?)"
done

[ "$DISPLAY_BACKEND" = vnc ] && echo "== screen: vncviewer localhost:5901"
echo "== booting $IMG in QEMU (snapshot mode, ${SMP} vCPUs, ${MEM} MiB, ${RES})"
echo "   x86 emulating arm64: expect a slow first boot (several minutes)."
echo "   Mouse clicks act as touch; ssh: ssh -p 2222 <user>@localhost"
exec qemu-system-aarch64 \
  -machine virt,gic-version=3 -cpu max,pauth-impdef=on -smp "$SMP" -m "$MEM" \
  -kernel "$W/Image" -initrd "$W/initramfs-linux.img" \
  -append "root=/dev/vda rw rootwait console=ttyAMA0 loglevel=4${QEMU_SHELL:+ o1s.shell=$QEMU_SHELL}" \
  -drive "file=$IMG,format=raw,if=virtio,snapshot=on" \
  -device "$GPUDEV,xres=${RES%x*},yres=${RES#*x}" \
  -device qemu-xhci -device usb-kbd -device usb-tablet \
  -netdev user,id=n0,hostfwd=tcp::2222-:22 -device virtio-net-pci,netdev=n0 \
  -device virtio-rng-pci \
  $( [ "$DISPLAY_BACKEND" = vnc ] && echo "-display none -vnc 127.0.0.1:1" || echo "-display $DISPLAY_BACKEND$GLOPT" ) \
  -serial mon:stdio
