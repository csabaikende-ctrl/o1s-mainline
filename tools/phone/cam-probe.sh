#!/bin/bash
# Phone side of tools/camera/run-cam-probe.sh; runs as root. Needs
# o1s_cam_probe.ko next to it. Usage: cam-probe.sh 0|1 (1 = apply).
D=$(cd "$(dirname "$0")" && pwd)
rmmod o1s_cam_probe 2>/dev/null
insmod "$D/o1s_cam_probe.ko" apply="${1:-0}"; echo "insmod exit $?"
rmmod o1s_cam_probe 2>/dev/null
dmesg | grep o1s-cam | tail -25
