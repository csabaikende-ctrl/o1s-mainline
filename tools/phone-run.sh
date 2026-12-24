#!/bin/bash
# phone-run.sh - start a program on the phone's screen from the laptop, with
# the same Mesa (Mali-G78 build) and Wayland session the app grid uses.
# Output stays in this terminal; Ctrl-C stops the program.
#
#   tools/phone-run.sh glmark2-es2-wayland --fullscreen
#   tools/phone-run.sh luanti
set -euo pipefail
PHONE=${PHONE:-user@10.21.0.2}
[ $# -gt 0 ] || { sed -n '2,8p' "$0"; exit 1; }
printf -v CMD '%q ' "$@"
exec ssh -t -i "$HOME/.ssh/o1s_phone" -o IdentitiesOnly=yes "$PHONE" \
  "export XDG_RUNTIME_DIR=/run/user/\$(id -u) WAYLAND_DISPLAY=wayland-1 \
   LD_LIBRARY_PATH=/opt/mesa-g78/lib GBM_BACKENDS_PATH=/opt/mesa-g78/lib/gbm \
   __EGL_VENDOR_LIBRARY_FILENAMES=/opt/mesa-g78/share/glvnd/egl_vendor.d/50_mesa.json \
   SDL_VIDEODRIVER=wayland; exec $CMD"
