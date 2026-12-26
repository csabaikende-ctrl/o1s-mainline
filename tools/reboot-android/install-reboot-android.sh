#!/bin/bash
# Install the "Reboot to Android" app on the phone (asks for your PIN).
# Works once the phone runs a kernel with reboot-mode support.
set -euo pipefail
. "$(dirname "$0")/../lib/phone.sh"
R=$O1S_TOOLS/reboot-android
phone_run --sudo --file "$R/o1s-reboot" --file "$R/o1s-reboot-android.desktop" install-desktop-app.sh o1s-reboot o1s-reboot-android.desktop
