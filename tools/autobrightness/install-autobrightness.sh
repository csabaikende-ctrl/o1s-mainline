#!/bin/bash
# Install the Auto brightness switch on the phone (sudo asks for your PIN).
set -euo pipefail
. "$(dirname "$0")/../lib/phone.sh"
A=$O1S_TOOLS/autobrightness
phone_run --sudo --file "$A/o1s-autobrightness" --file "$A/o1s-autobrightness.desktop" install-desktop-app.sh o1s-autobrightness o1s-autobrightness.desktop
ssh "${SSHOPT[@]}" "$PHONE" 'echo "auto brightness is now: $(o1s-autobrightness status)"'
