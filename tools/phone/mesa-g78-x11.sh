#!/bin/bash
# Phone side of tools/mesa-g78-x11.sh; runs as the phone user. Needs SHA and VER.
set -euo pipefail
W=$HOME/mesa-g78-x11; cd "$W"
NEED=""; for p in python-ply byacc flex bison python-mako python-yaml python-packaging glslang meson ninja clang libclc spirv-llvm-translator wayland-protocols libxshmfence libxxf86vm libxrandr; do pacman -Q $p >/dev/null 2>&1 || NEED="$NEED $p"; done
[ -z "$NEED" ] || { echo "== build tools needed:$NEED (your PIN)"; sudo pacman -Syu --needed --noconfirm $NEED; }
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
