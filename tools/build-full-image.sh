#!/bin/bash
# build-full-image.sh - build a complete, fresh S21 (o1s) Linux root image with
# everything that can be baked into it, in its own folder (artifacts/full/), so
# an existing image and its tethered-boot overlay stay untouched:
#
#   Arch Linux ARM + Phosh, kernel modules (speakers on, vibrator), firmware
#   Denial (phone shell), Droidloom + Google Play (Android apps)
#   G78 Mesa (GPU, Wayland + X11/GLX)
#   grown to SIZE (default 32G, sparse)
#
# Steam, Vulkan (PanVK) and the sensor hub, thermal and Bluetooth services are
# installed on the running phone afterwards (they build or fetch natively
# there): tools/setup.sh finish --all.
#
# Needs a built kernel (tools/build.sh) and root:
#   sudo tools/build-full-image.sh            asks your PIN (twice, hidden)
#   sudo O1S_PIN_FILE=file tools/build-full-image.sh
#   SIZE=64G  GAPPS=0  MESA=0                 options
#
# Steps are logged to artifacts/full/logs and skipped when already done, so it
# can be re-run after a failure. The G78 Mesa step runs under ARM emulation and
# takes several hours.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT=$ROOT/artifacts/full
IMG=$OUT/rootfs-o1s.img
OVL=$OUT/tether-overlay.qcow2
LOGS=$OUT/logs
SIZE=${SIZE:-32G}
fail() { printf '\nbuild-full-image: %s\n' "$*" >&2; exit 1; }

[ "$(id -u)" = 0 ] || fail "run with sudo"
[ -s "$ROOT/artifacts/Image" ] || fail "no kernel: run tools/build.sh first"
[ -e "$OVL" ] && fail "$OVL exists: a phone already booted this image. Move it away to rebuild."
mkdir -p "$LOGS"

PIN_DIR=$(mktemp -d); chmod 700 "$PIN_DIR"
trap 'shred -u "$PIN_DIR/pin" 2>/dev/null; rm -rf "$PIN_DIR"' EXIT
if [ -n "${O1S_PIN_FILE:-}" ]; then
  install -m 600 "$O1S_PIN_FILE" "$PIN_DIR/pin"
elif [ ! -f "$OUT/done.rootfs" ]; then
  echo "Your PIN is the phone's login password, lock screen PIN and sudo password."
  echo "Digits only, 4 to 16. It is used for this build and not saved."
  while :; do
    read -rsp "New PIN: " p1 </dev/tty || fail "no PIN given"; echo
    case "$p1" in ''|*[!0-9]*) echo "  digits only"; continue;; esac
    [ ${#p1} -ge 4 ] && [ ${#p1} -le 16 ] || { echo "  4 to 16 digits"; continue; }
    read -rsp "Same PIN again: " p2 </dev/tty || fail "no PIN given"; echo
    [ "$p1" = "$p2" ] && break
    echo "  the two PINs differ"
  done
  printf '%s\n' "$p1" > "$PIN_DIR/pin"; chmod 600 "$PIN_DIR/pin"; p1=; p2=
fi

step() { # step NAME command...
  local n=$1; shift
  if [ -f "$OUT/done.$n" ]; then echo "== $n: already done"; return 0; fi
  echo "== $n ($(date +%H:%M)), log: $LOGS/$n.log"
  "$@" > "$LOGS/$n.log" 2>&1 || { echo "== $n FAILED. Last lines:"; tail -n 20 "$LOGS/$n.log"; exit 1; }
  date -Is > "$OUT/done.$n"
}

export IMG
step rootfs env O1S_USER=user O1S_PIN_FILE="$PIN_DIR/pin" IMG_SIZE=12G "$ROOT/tools/build-rootfs.sh"
step denial "$ROOT/tools/add-denial.sh"
if [ "${GAPPS:-1}" = 1 ]; then step droidloom "$ROOT/tools/add-droidloom.sh"
else step droidloom "$ROOT/tools/add-droidloom.sh" --no-gapps; fi
[ "${MESA:-1}" = 1 ] && step mesa "$ROOT/tools/add-mesa-g78.sh"
step grow "$ROOT/tools/grow-image.sh" "$SIZE"

if [ -n "${SUDO_USER:-}" ]; then chown -R "$SUDO_USER:" "$OUT"; fi
cat <<EOF

== Finished: $IMG
Boot it tethered (your old image and overlay are not touched):
  sudo IMG=$IMG OVL=$OVL tools/tether-root.sh
then Volume Up + Power on the phone, log in with your PIN, and in a second
terminal install the on-phone parts (sensor hub, thermal, Wi-Fi fix, Bluetooth address,
Steam, Vulkan):
  tools/setup.sh finish --all
EOF
