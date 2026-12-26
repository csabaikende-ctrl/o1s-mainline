#!/bin/bash
# Rebuild the G78 Mesa (/opt/mesa-g78) ON THE PHONE with X11/GLX support.
#
# The first G78 build was Wayland-only (-Dplatforms=wayland -Dglx=disabled).
# X11 apps (Steam's client and browser UI, anything through Xwayland) then load
# the stock libGLX_mesa, whose libgallium has no G78 entry, so they fall back
# to llvmpipe on the CPU (Steam's Big Picture ran at 5-10 fps).
# Same Mesa 26.3.2 + G78 patch, now with -Dplatforms=x11,wayland -Dglx=dri and
# the llvmpipe CPU fallback (QEMU tests, broken GPU), so
# /opt/mesa-g78 also ships libGLX_mesa.so.0 (found first via ld.so.conf).
#
# Run from the laptop while the phone runs Linux (asks for your PIN once at
# the end, to install). Build takes ~30-60 min on the phone; re-running
# resumes. The previous /opt/mesa-g78 is kept as /opt/mesa-g78.prev.
#   tools/mesa-g78-x11.sh            build + install
#   tools/mesa-g78-x11.sh rollback   put /opt/mesa-g78.prev back
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
PHONE=${PHONE:-user@10.21.0.2}
KEY=(-i "$HOME/.ssh/o1s_phone" -o IdentitiesOnly=yes)
VER=26.3.2
TARBALL=$ROOT/artifacts/mesa/mesa-$VER.tar.xz
SHA=$(grep -E '^SHA=' "$ROOT/tools/add-mesa-g78.sh" | head -1 | cut -d= -f2 | tr -d "\"'")

if [ "${1:-}" = rollback ]; then
  exec ssh -t "${KEY[@]}" "$PHONE" '[ -d /opt/mesa-g78.prev ] || { echo "no /opt/mesa-g78.prev"; exit 1; }; sudo sh -c "rm -rf /opt/mesa-g78 && mv /opt/mesa-g78.prev /opt/mesa-g78 && ldconfig" && echo "rolled back; log out of the shell or reboot to apply"'
fi

[ -f "$TARBALL" ] || { echo "missing $TARBALL" >&2; exit 1; }
echo "$SHA  $TARBALL" | sha256sum -c --quiet - || { echo "mesa tarball checksum mismatch" >&2; exit 1; }
ssh "${KEY[@]}" "$PHONE" 'mkdir -p ~/mesa-g78-x11'
scp -q "${KEY[@]}" "$TARBALL" "$ROOT/mesa/patch_mesa_g78.py" "$PHONE:mesa-g78-x11/"
# The phone part (tools/phone/mesa-g78-x11.sh) runs from a file, not stdin, so
# sudo there gets a terminal.
scp -q "${KEY[@]}" "$ROOT/tools/phone/mesa-g78-x11.sh" "$PHONE:mesa-g78-x11/phone-part.sh"
ssh -t "${KEY[@]}" "$PHONE" "SHA=$SHA VER=$VER bash mesa-g78-x11/phone-part.sh"
