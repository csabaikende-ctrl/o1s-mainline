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
# The phone part runs from a file (not stdin) so sudo there gets a terminal.
PART=$(mktemp); trap 'rm -f "$PART"' EXIT
cat > "$PART" <<'PHONE'
set -euo pipefail
W=$HOME/mesa-g78-x11; cd "$W"
NEED=""; for p in python-ply byacc flex bison python-mako python-yaml python-packaging glslang meson ninja clang libclc spirv-llvm-translator wayland-protocols libxshmfence libxxf86vm libxrandr; do pacman -Q $p >/dev/null 2>&1 || NEED="$NEED $p"; done
[ -z "$NEED" ] || { echo "== build tools needed:$NEED (your PIN)"; sudo pacman -S --needed --noconfirm $NEED; }
echo "$SHA  mesa-$VER.tar.xz" | sha256sum -c --quiet -
if [ ! -d src ]; then
  mkdir src && tar -xf mesa-$VER.tar.xz -C src --strip-components=1
  (cd src && python3 -I ../patch_mesa_g78.py)
fi
grep -q 'PAN_PROD_ID(9, 2, 2)' src/src/panfrost/model/pan_model.c || { echo "G78 patch missing"; exit 1; }
# llvmpipe is the CPU fallback: without it nothing can draw when the Mali
# driver is unusable (QEMU tests, a broken GPU). Re-running with an older
# build directory reconfigures it with the current options.
if [ -f build/build.ninja ]; then RECONF=--reconfigure; else rm -rf build; RECONF=; fi
if true; then
  meson setup $RECONF build src --prefix=/opt/mesa-g78 --libdir=lib --buildtype=release \
    -Dgallium-drivers=panfrost,llvmpipe -Dvulkan-drivers= -Dplatforms=x11,wayland -Dglx=dri \
    -Degl=enabled -Dgbm=enabled -Dglvnd=enabled -Dgles1=disabled -Dgles2=enabled \
    -Dllvm=enabled -Dmesa-clc=auto -Dvideo-codecs= -Dvalgrind=disabled \
    -Dlibunwind=disabled -Dlmsensors=disabled -Dtools=
fi
# 6 jobs: leaves headroom for the shell; o1s-thermald throttles if it gets hot.
nice -n 10 ninja -C build -j6
rm -rf stage && DESTDIR=$W/stage ninja -C build install >/dev/null
S=$W/stage/opt/mesa-g78
for f in lib/libGLX_mesa.so.0 lib/libEGL_mesa.so.0 lib/libgbm.so.1 share/glvnd/egl_vendor.d/50_mesa.json; do
  [ -e "$S/$f" ] || { echo "install incomplete: $f missing"; exit 1; }
done
nm -D --defined-only "$S"/lib/libgallium-*.so | grep -q loader_dri3_swap_buffers_msc || { echo "built without DRI3/X11"; exit 1; }
grep -aq llvmpipe "$S"/lib/libgallium-*.so || { echo "built without the llvmpipe fallback"; exit 1; }
echo "== installing (your PIN for sudo)"
sudo sh -c "rm -rf /opt/mesa-g78.prev && mv /opt/mesa-g78 /opt/mesa-g78.prev && cp -a '$S' /opt/mesa-g78 && ldconfig"
echo "== check"
DISPLAY=:0 glxinfo -B 2>/dev/null | grep -E 'OpenGL renderer|Accelerated' || true
echo "done. Log out of the shell or reboot so running apps pick it up."
echo "Build files are in $W (about 1-2 GB); delete them once it all works."
PHONE
scp -q "${KEY[@]}" "$PART" "$PHONE:mesa-g78-x11/phone-part.sh"
ssh -t "${KEY[@]}" "$PHONE" "SHA=$SHA VER=$VER bash mesa-g78-x11/phone-part.sh"
