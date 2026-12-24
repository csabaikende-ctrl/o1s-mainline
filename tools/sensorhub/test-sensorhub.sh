#!/bin/bash
# Bring up the Broadcom sensor hub on a tethered mainline boot and record it.
#
# Runs on the laptop. Copies the stock lhd runtime (pulled from Lineage into
# artifacts/android-lhd-root), loads broadcom-sensorhub, starts lhd for SECS
# seconds with SPI frame logging on, then stops it and fetches the logs to
# artifacts/sensorhub-linux/<timestamp>/.
#
# Asks for the phone user's sudo password once. Never touches /efs: it refuses
# to run if /efs is mounted.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
RT="$ROOT/artifacts/android-lhd-root"
KEY="$HOME/.ssh/o1s_phone"
PHONE=user@10.21.0.2
SECS=${SECS:-60}
OUT="$ROOT/artifacts/sensorhub-linux/$(date +%Y%m%d-%H%M%S)"
SSH=(ssh -i "$KEY" -o IdentitiesOnly=yes)

[ -f "$RT/bin/lhd" ] && [ -f "$RT/lib64/lhd_shim.so" ] && [ -f "$RT/etc/lhd-linux.conf" ] \
	|| { echo "missing lhd runtime in $RT" >&2; exit 1; }

echo "== copying the lhd runtime to the phone"
"${SSH[@]}" "$PHONE" 'rm -rf ~/lhd-root'
scp -q -r -i "$KEY" -o IdentitiesOnly=yes "$RT" "$PHONE:lhd-root"

echo "== running on the phone (sudo password needed)"
scp -q -i "$KEY" -o IdentitiesOnly=yes "$(dirname "$0")/phone-run.sh" "$PHONE:sensorhub-run.sh"
"${SSH[@]}" -t "$PHONE" "sudo SECS=$SECS sh /home/user/sensorhub-run.sh"

echo "== fetching logs"
mkdir -p "$OUT"
scp -q -r -i "$KEY" -o IdentitiesOnly=yes "$PHONE:/var/log/lhd/*" "$OUT/"
ls -la "$OUT"
echo "saved in $OUT"
