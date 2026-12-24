#!/bin/bash
# Install the Auto brightness switch on the phone (sudo asks for your PIN).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
PHONE=${PHONE:-user@10.21.0.2}
SSH=(ssh -i "$HOME/.ssh/o1s_phone" -o IdentitiesOnly=yes "$PHONE")
scp -q -i "$HOME/.ssh/o1s_phone" -o IdentitiesOnly=yes \
  "$HERE/o1s-autobrightness" "$HERE/o1s-autobrightness.desktop" "$PHONE:/tmp/"
"${SSH[@]}" -t 'sudo install -m755 /tmp/o1s-autobrightness /usr/local/bin/o1s-autobrightness &&
  sudo install -m644 /tmp/o1s-autobrightness.desktop /usr/share/applications/o1s-autobrightness.desktop &&
  rm -f /tmp/o1s-autobrightness /tmp/o1s-autobrightness.desktop &&
  echo "installed; auto brightness is now: $(o1s-autobrightness status)"'
