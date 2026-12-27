#!/bin/bash
# install-hid-microsoft.sh - install hid-microsoft.ko (Xbox controllers over
# Bluetooth, with the truncated-descriptor fix) on the phone and load it.
# Build it first: tools/controller/build-hid-microsoft.sh. Asks for your PIN.
# Check: the controller shows up in `cat /proc/bus/input/devices`.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
KO=$ROOT/artifacts/hid-modules/hid-microsoft.ko
[ -f "$KO" ] || { echo "missing $KO (tools/controller/build-hid-microsoft.sh)" >&2; exit 1; }
# Keep the laptop's staged module tree in step, so a later overlay module
# sync carries it along.
for d in "$ROOT"/artifacts/modroot/lib/modules/*/; do
  [ -d "$d" ] && install -D -m644 "$KO" "$d/updates/hid-microsoft.ko"
done
. "$ROOT/tools/lib/phone.sh"
phone_run --sudo --file "$KO" install-hid-microsoft.sh
