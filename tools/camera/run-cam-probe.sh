#!/bin/bash
# Run the front camera probe module on the phone (tethered Linux boot).
#   run-cam-probe.sh          read-only dump, changes nothing
#   run-cam-probe.sh apply    power the sensor, read its ID, restore everything
set -euo pipefail
. "$(dirname "$0")/../lib/phone.sh"
APPLY=0
[ "${1:-}" = apply ] && APPLY=1
phone_run --sudo --file "$O1S_TOOLS/camera/o1s_cam_probe.ko" cam-probe.sh "$APPLY"
