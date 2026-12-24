#!/bin/bash
# Install the "Reboot to Android" app on the phone (asks for your PIN).
# Works once the phone runs a kernel with reboot-mode support.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
PHONE=${PHONE:-user@10.21.0.2}
KEY=(-i "$HOME/.ssh/o1s_phone" -o IdentitiesOnly=yes)
scp -q "${KEY[@]}" "$HERE/o1s-reboot" "$HERE/o1s-reboot-android.desktop" "$PHONE:/tmp/"
ssh -t "${KEY[@]}" "$PHONE" 'sudo install -m 755 /tmp/o1s-reboot /usr/local/bin/o1s-reboot && sudo install -m 644 /tmp/o1s-reboot-android.desktop /usr/share/applications/o1s-reboot-android.desktop && rm -f /tmp/o1s-reboot /tmp/o1s-reboot-android.desktop && echo installed'
