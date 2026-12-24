#!/bin/bash
# phone-record.sh - record the phone's screen over the tether and fetch it.
#
#   tools/phone-record.sh [name]      Ctrl-C stops; saves ~/phone-<name>.mkv
#
# Records Matroska (stays playable if anything crashes mid-recording) at the
# panel's full 1080x2400. wf-recorder's own output-region math is wrong on
# Denial (it captures a 720x1600 corner), so an over-sized geometry is passed
# on purpose: wf-recorder rejects it and falls back to the whole output.
set -uo pipefail
PHONE=${PHONE:-user@10.21.0.2}
NAME=${1:-$(date +%Y%m%d-%H%M%S)}
OUT="$HOME/phone-$NAME.mkv"
SSH=(ssh -i "$HOME/.ssh/o1s_phone" -o IdentitiesOnly=yes)

"${SSH[@]}" "$PHONE" 'command -v wf-recorder >/dev/null' ||
  { echo "wf-recorder is missing on the phone: ssh -t $PHONE sudo pacman -S wf-recorder"; exit 1; }

echo "== recording (Ctrl-C to stop)"
"${SSH[@]}" -t "$PHONE" 'XDG_RUNTIME_DIR=/run/user/$(id -u) WAYLAND_DISPLAY=wayland-1 \
  wf-recorder -g "0,0 9999x9999" -f /tmp/o1s-rec.mkv 2>&1 | grep -vE "^\[|Invalid region|selected region"'
sleep 1
scp -q -i "$HOME/.ssh/o1s_phone" -o IdentitiesOnly=yes "$PHONE:/tmp/o1s-rec.mkv" "$OUT" &&
  "${SSH[@]}" "$PHONE" 'rm -f /tmp/o1s-rec.mkv' &&
  echo "== saved $OUT"
