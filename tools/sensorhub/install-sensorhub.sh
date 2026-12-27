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
for d in "$ROOT"/artifacts/modroot/lib/modules/*/; do
  [ -d "$d" ] && install -D -m644 "$KO" "$d/updates/sensorhub/broadcom-sensorhub.ko"
done
ssh -i "$KEY" -o IdentitiesOnly=yes "$PHONE" 'rm -rf ~/sensorhub-install'
scp -q -r -i "$KEY" -o IdentitiesOnly=yes "$T" "$PHONE:sensorhub-install"
ssh -t -i "$KEY" -o IdentitiesOnly=yes "$PHONE" 'sudo sh /home/user/sensorhub-install/install-on-phone.sh'
