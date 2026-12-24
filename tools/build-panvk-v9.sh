#!/bin/bash
# Experimental Vulkan for the Exynos 2100 Mali-G78 (Valhall v9, job manager).
#
# Upstream Mesa PanVK has no v9 backend. FristOneRR's PanVK fork
# (github.com/FristOneRR-Admin/FristOneRR-Panvk-Source, MIT) adds one, but is
# built and tested for Android's kbase driver only. This script builds it for
# Linux against the panfrost kernel driver, natively on the phone, and installs
# it side by side in /opt/panvk-v9. It is NOT registered as a system Vulkan
# driver: only programs started through `panvk-run` see it, so the working
# OpenGL ES stack is never affected.
#
# Run from the laptop while the phone is booted (tethered) and reachable:
#   tools/build-panvk-v9.sh deps      # install build packages (sudo, PIN)
#   tools/build-panvk-v9.sh build     # push source, compile in phone RAM (~30-60 min)
#   tools/build-panvk-v9.sh follow    # watch the live build output again
#   tools/build-panvk-v9.sh status    # progress / result of the build
#   tools/build-panvk-v9.sh install   # install to /opt/panvk-v9 + panvk-run (sudo)
#   tools/build-panvk-v9.sh test      # vulkaninfo, then a few seconds of vkcube
#   tools/build-panvk-v9.sh remove    # delete it again and the build packages (sudo)
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC=${PANVK_SRC:-$ROOT/../sources/panvk-v9}
PHONE=${PHONE:-user@10.21.0.2}
KEY=${KEY:-$HOME/.ssh/o1s_phone}
SSH=(ssh -i "$KEY" -o IdentitiesOnly=yes -o ConnectTimeout=10)
PREFIX=/opt/panvk-v9
# Build in tmpfs: fast, and nothing grows the tethered root overlay.
WORK=/tmp/panvk-v9
JOBS=${JOBS:-6}
ICD=$PREFIX/share/vulkan/icd.d/panfrost_icd.aarch64.json
DEPS="pkgconf meson ninja clang llvm libclc spirv-llvm-translator spirv-tools glslang \
python-mako python-yaml python-packaging libdrm wayland wayland-protocols \
vulkan-icd-loader vulkan-tools"

fail() { echo "error: $*" >&2; exit 1; }
phone() { "${SSH[@]}" "$PHONE" "$@"; }
phone_t() { "${SSH[@]}" -t "$PHONE" "$@"; }

case "${1:-}" in
deps)
  # Remember which packages this added, so `remove` takes away exactly those.
  phone_t "for p in $DEPS; do pacman -Q \$p >/dev/null 2>&1 || echo \$p; done > ~/.panvk-v9-added-deps; \
    echo 'adding:' \$(cat ~/.panvk-v9-added-deps); \
    sudo pacman -S --needed --noconfirm $DEPS"
  ;;

build)
  [ -f "$SRC/src/panfrost/vulkan/meson.build" ] || fail "PanVK source not found at $SRC"
  grep -q "host_machine.system() == 'android'" "$SRC/meson.build" ||
    fail "Linux build patch (Android-only -llog) missing in $SRC/meson.build"
  grep -q panvk_jm_drm_queue_submit "$SRC/src/panfrost/vulkan/jm/panvk_vX_gpu_queue.c" ||
    fail "panfrost submit path missing: apply mesa/panvk-v9-linux.patch to $SRC"
  phone "command -v meson clang >/dev/null" || fail "build packages missing: run '$0 deps' first"
  phone "systemctl --user is-active --quiet panvk-v9-build" && fail "a build is already running ('$0 status')"
  echo "== pushing source ($(du -sh --exclude=.git "$SRC" | cut -f1))"
  tar -C "$SRC" --exclude=.git -czf - . | phone "rm -rf $WORK && mkdir -p $WORK/src && tar -xzf - -C $WORK/src"
  phone "cat > $WORK/build.sh" <<EOF
#!/bin/bash
set -euo pipefail
cd $WORK
if [ ! -f build/build.ninja ]; then
  rm -rf build
  CC=clang CXX=clang++ meson setup build src --prefix=$PREFIX --libdir=lib \\
    --buildtype=release -Dgallium-drivers= -Dvulkan-drivers=panfrost \\
    -Dpanfrost-kmds=panfrost,kbase -Dplatforms=wayland -Dglx=disabled \\
    -Degl=disabled -Dgbm=disabled -Dopengl=false -Dgles1=disabled \\
    -Dgles2=disabled -Dllvm=enabled -Dmesa-clc=auto -Dvideo-codecs= \\
    -Dvalgrind=disabled -Dlibunwind=disabled -Dlmsensors=disabled -Dtools= \\
    -Dvulkan-layers= -Dbuild-tests=false
fi
ninja -C build -j$JOBS
echo BUILD-OK
EOF
  # systemd-run keeps the build alive if the SSH session drops.
  # A finished or failed earlier run leaves the unit loaded; clear it first.
  phone "systemctl --user reset-failed panvk-v9-build 2>/dev/null; systemctl --user stop panvk-v9-build 2>/dev/null; true"
  phone "chmod +x $WORK/build.sh && systemd-run --user --unit=panvk-v9-build \
    --property=StandardOutput=file:$WORK/build.log --property=StandardError=file:$WORK/build.log \
    --nice=5 $WORK/build.sh"
  echo "== building on the phone with $JOBS jobs (live output below)."
  echo "   Ctrl-C only stops watching; the build keeps running. Resume with: $0 follow"
  exec "$0" follow
  ;;

follow)
  # Live build output; ends by itself when the build finishes or fails.
  phone "tail -n 20 -F $WORK/build.log 2>/dev/null & t=\$!; \
    while systemctl --user is-active --quiet panvk-v9-build; do sleep 2; done; \
    sleep 1; kill \$t 2>/dev/null; \
    grep -q BUILD-OK $WORK/build.log && echo '== BUILD OK, next: install' || echo '== BUILD FAILED (see the error lines above)'"
  ;;

status)
  phone "s=\$(systemctl --user is-active panvk-v9-build 2>/dev/null || true); echo \"state: \${s:-finished}\"; \
    tail -n 4 $WORK/build.log 2>/dev/null | cut -c1-160; \
    grep -q BUILD-OK $WORK/build.log 2>/dev/null && echo 'result: OK, run: install' || \
    { grep -E 'error:|FAILED' $WORK/build.log 2>/dev/null | head -5; true; }"
  ;;

install)
  phone "grep -q BUILD-OK $WORK/build.log" || fail "no finished build in $WORK ('$0 status')"
  phone "cat > $WORK/panvk-run" <<EOF
#!/bin/sh
# Run a program with the experimental PanVK v9 Vulkan driver only.
export VK_DRIVER_FILES=$ICD
export PAN_I_WANT_A_BROKEN_VULKAN_DRIVER=1
exec "\$@"
EOF
  phone_t "sudo sh -c 'ninja -C $WORK/build install >/dev/null && install -m755 $WORK/panvk-run /usr/local/bin/panvk-run' && \
    ls -l $ICD $PREFIX/lib/libvulkan_panfrost.so /usr/local/bin/panvk-run && echo installed"
  ;;

test)
  phone "[ -x /usr/local/bin/panvk-run ]" || fail "not installed ('$0 install')"
  echo "== vulkaninfo"
  phone "panvk-run vulkaninfo --summary 2>&1 | grep -vE '^\s*$' | head -40" || true
  echo "== vkcube for 8 seconds on the phone screen (watch the phone)"
  phone "export XDG_RUNTIME_DIR=/run/user/\$(id -u) WAYLAND_DISPLAY=wayland-1; \
    timeout 8 panvk-run vkcube --wsi wayland 2>&1 | tail -5; echo \"vkcube exit: \$?\"" || true
  echo "== kernel GPU messages"
  phone "dmesg 2>/dev/null | grep -iE 'panfrost' | tail -5" || true
  ;;

remove)
  phone_t "sudo sh -c 'rm -rf $PREFIX /usr/local/bin/panvk-run'; rm -rf $WORK; \
    d=\$(cat ~/.panvk-v9-added-deps 2>/dev/null); [ -n \"\$d\" ] && sudo pacman -Rns --noconfirm \$d; \
    rm -f ~/.panvk-v9-added-deps; echo removed"
  ;;

*)
  sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
  exit 1
  ;;
esac
