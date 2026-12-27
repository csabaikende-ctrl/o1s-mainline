#!/bin/bash
# Phone side of tools/build-panvk-v9.sh; runs as the phone user (uses sudo
# where needed). Usage: panvk.sh deps|start|follow|status|install|test|remove
# "start" expects the source already unpacked in $WORK/src.
set -uo pipefail
PREFIX=/opt/panvk-v9
WORK=/tmp/panvk-v9
JOBS=${JOBS:-6}
ICD=$PREFIX/share/vulkan/icd.d/panfrost_icd.aarch64.json
DEPS="pkgconf meson ninja clang llvm libclc spirv-llvm-translator spirv-tools glslang
python-mako python-yaml python-packaging libdrm wayland wayland-protocols
vulkan-icd-loader vulkan-tools libx11 libxcb libxrandr libxshmfence xorgproto"
fail() { echo "error: $*" >&2; exit 1; }
case "${1:-}" in
deps)
  # Remember which packages this added, so `remove` takes away exactly those.
  for p in $DEPS; do pacman -Q $p >/dev/null 2>&1 || echo $p; done > ~/.panvk-v9-added-deps
  echo "adding:" $(cat ~/.panvk-v9-added-deps)
  # -Syu: stale package lists make -S fail with 404s (see phone-steam-setup.sh)
  sudo pacman -Syu --needed --noconfirm $DEPS ;;
check)
  command -v meson >/dev/null && command -v clang >/dev/null || fail "build packages missing: run deps first"
  systemctl --user is-active --quiet panvk-v9-build && fail "a build is already running (status)"
  exit 0 ;;
start)
  [ -f $WORK/src/meson.build ] || fail "no source in $WORK/src"
  cat > $WORK/build.sh <<B
#!/bin/bash
set -euo pipefail
cd $WORK
if [ ! -f build/build.ninja ]; then
  rm -rf build
  CC=clang CXX=clang++ meson setup build src --prefix=$PREFIX --libdir=lib \\
    --buildtype=release -Dgallium-drivers= -Dvulkan-drivers=panfrost \\
    -Dpanfrost-kmds=panfrost,kbase -Dplatforms=x11,wayland -Dglx=disabled \\
    -Degl=disabled -Dgbm=disabled -Dopengl=false -Dgles1=disabled \\
    -Dgles2=disabled -Dllvm=enabled -Dmesa-clc=auto -Dvideo-codecs= \\
    -Dvalgrind=disabled -Dlibunwind=disabled -Dlmsensors=disabled -Dtools= \\
    -Dvulkan-layers= -Dbuild-tests=false
fi
ninja -C build -j$JOBS
echo BUILD-OK
B
  # systemd-run keeps the build alive if the SSH session drops.
  # A finished or failed earlier run leaves the unit loaded; clear it first.
  systemctl --user reset-failed panvk-v9-build 2>/dev/null; systemctl --user stop panvk-v9-build 2>/dev/null
  chmod +x $WORK/build.sh
  systemd-run --user --unit=panvk-v9-build \
    --property=StandardOutput=file:$WORK/build.log --property=StandardError=file:$WORK/build.log \
    --nice=5 $WORK/build.sh
  echo "== building on the phone with $JOBS jobs" ;;
follow)
  # Live build output; ends by itself when the build finishes or fails.
  tail -n 20 -F $WORK/build.log 2>/dev/null & t=$!
  while systemctl --user is-active --quiet panvk-v9-build; do sleep 2; done
  sleep 1; kill $t 2>/dev/null
  grep -q BUILD-OK $WORK/build.log && echo '== BUILD OK, next: install' || echo '== BUILD FAILED (see the error lines above)' ;;
status)
  s=$(systemctl --user is-active panvk-v9-build 2>/dev/null || true); echo "state: ${s:-finished}"
  tail -n 4 $WORK/build.log 2>/dev/null | cut -c1-160
  grep -q BUILD-OK $WORK/build.log 2>/dev/null && echo 'result: OK, run: install' ||
    { grep -E 'error:|FAILED' $WORK/build.log 2>/dev/null | head -5; true; } ;;
install)
  grep -q BUILD-OK $WORK/build.log 2>/dev/null || fail "no finished build in $WORK (status)"
  cat > $WORK/panvk-run <<R
#!/bin/sh
# Run a program with the experimental PanVK v9 Vulkan driver only.
export VK_DRIVER_FILES=$ICD
export PAN_I_WANT_A_BROKEN_VULKAN_DRIVER=1
exec "\$@"
R
  sudo sh -c "ninja -C $WORK/build install >/dev/null && install -m755 $WORK/panvk-run /usr/local/bin/panvk-run" &&
    ls -l $ICD $PREFIX/lib/libvulkan_panfrost.so /usr/local/bin/panvk-run && echo installed ;;
test)
  [ -x /usr/local/bin/panvk-run ] || fail "not installed (install)"
  echo "== vulkaninfo"
  panvk-run vulkaninfo --summary 2>&1 | grep -vE '^\s*$' | sed -n 1,40p
  echo "== vkcube for 8 seconds on the phone screen (watch the phone)"
  export XDG_RUNTIME_DIR=/run/user/$(id -u) WAYLAND_DISPLAY=wayland-1
  timeout 8 panvk-run vkcube --wsi wayland 2>&1 | tail -5; echo "vkcube exit: $?"
  echo "== kernel GPU messages"
  dmesg 2>/dev/null | grep -iE 'panfrost' | tail -5
  exit 0 ;;
remove)
  sudo sh -c "rm -rf $PREFIX /usr/local/bin/panvk-run"; rm -rf $WORK
  d=$(cat ~/.panvk-v9-added-deps 2>/dev/null); [ -n "$d" ] && sudo pacman -Rns --noconfirm $d
  rm -f ~/.panvk-v9-added-deps; echo removed ;;
*) echo "usage: panvk.sh deps|check|start|follow|status|install|test|remove" >&2; exit 1 ;;
esac
