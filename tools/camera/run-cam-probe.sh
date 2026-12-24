#!/bin/bash
# Run the front camera probe module on the phone (tethered Linux boot).
#   run-cam-probe.sh          read-only dump, changes nothing
#   run-cam-probe.sh apply    power the sensor, read its ID, restore everything
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
KEY=~/.ssh/o1s_phone
PHONE=user@10.21.0.2
APPLY=0
[ "${1:-}" = apply ] && APPLY=1

scp -q -i "$KEY" "$HERE/o1s_cam_probe.ko" "$PHONE:/tmp/o1s_cam_probe.ko"
ssh -t -i "$KEY" "$PHONE" "sudo sh -c '
  rmmod o1s_cam_probe 2>/dev/null
  insmod /tmp/o1s_cam_probe.ko apply=$APPLY; echo \"insmod exit \$?\"
  rmmod o1s_cam_probe 2>/dev/null
  dmesg | grep o1s-cam | tail -25
'"
