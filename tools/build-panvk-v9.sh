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
. "$ROOT/tools/lib/phone.sh"
WORK=/tmp/panvk-v9
JOBS=${JOBS:-6}
# The phone-side steps live in tools/phone/panvk.sh (also used by tools/windows/o1s.ps1).
pv() { phone_run --env "JOBS=$JOBS" panvk.sh "$@"; }

case "${1:-}" in
deps|follow|status|install|test|remove) pv "$1" ;;
build)
  [ -f "$SRC/src/panfrost/vulkan/meson.build" ] || phone_fail "PanVK source not found at $SRC"
  grep -q "host_machine.system() == 'android'" "$SRC/meson.build" ||
    phone_fail "Linux build patch (Android-only -llog) missing in $SRC/meson.build"
  grep -q panvk_jm_drm_queue_submit "$SRC/src/panfrost/vulkan/jm/panvk_vX_gpu_queue.c" ||
    phone_fail "panfrost submit path missing: apply mesa/panvk-v9-linux.patch to $SRC"
  grep -q "PAN_PROD_ID(9, 2, 2)" "$SRC/src/panfrost/model/pan_model.c" ||
    phone_fail "G78 model entry missing: run (cd $SRC && python3 $ROOT/mesa/patch_mesa_g78.py)"
  grep -q bi_unhandled_intrinsics "$SRC/src/panfrost/vulkan/panvk_vX_shader.c" ||
    phone_fail "shader safety net missing: (cd $SRC && git apply $ROOT/mesa/panvk-v9-reject-unhandled-intrinsics.patch)"
  pv check
  echo "== pushing source ($(du -sh --exclude=.git "$SRC" | cut -f1))"
  tar -C "$SRC" --exclude=.git -czf - . | ssh "${SSHOPT[@]}" "$PHONE" "rm -rf $WORK && mkdir -p $WORK/src && tar -xzf - -C $WORK/src"
  pv start
  echo "   Ctrl-C only stops watching; the build keeps running. Resume with: $0 follow"
  pv follow
  ;;
*)
  sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
  exit 1
  ;;
esac
