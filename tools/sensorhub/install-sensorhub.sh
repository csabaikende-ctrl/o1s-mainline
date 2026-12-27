#!/bin/bash
# Install the sensor hub driver, stock lhd runtime and boot service on the
# tethered phone, start it, and show the accelerometer. Asks for the phone
# user's sudo password once.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
KEY="$HOME/.ssh/o1s_phone"
PHONE=user@10.21.0.2
KO="$ROOT/linux/drivers/sensorhub/brcm/broadcom-sensorhub.ko"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
cp "$KO" "$T/"
cp -r "$ROOT/artifacts/android-lhd-root" "$T/lhd-root"
cp "$ROOT"/tools/sensorhub/{o1s-sensorhub-prepare,o1s-sensorhub-enable,o1s-sensorhub.service,81-o1s-accel.rules,install-on-phone.sh} "$T/"
# Keep the laptop's module tree in step, so the next tether sync matches.
M=$(ls -d "$ROOT"/artifacts/modroot/lib/modules/*/kernel/drivers/sensorhub/brcm 2>/dev/null | head -1 || true)
[ -n "$M" ] && cp "$KO" "$M/"
ssh -i "$KEY" -o IdentitiesOnly=yes "$PHONE" 'rm -rf ~/sensorhub-install'
scp -q -r -i "$KEY" -o IdentitiesOnly=yes "$T" "$PHONE:sensorhub-install"
ssh -t -i "$KEY" -o IdentitiesOnly=yes "$PHONE" 'sudo sh /home/user/sensorhub-install/install-on-phone.sh'
