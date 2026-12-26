#!/bin/bash
# test-speakers.sh - first on-device test of the AP-direct ABOX speakers,
# over SSH on a tethered (or native) boot. Runs from the PC:
#
#   tools/test-speakers.sh            bring audio up once, report, play a tone
#   tools/test-speakers.sh enable     make it start at every boot (after a pass)
#
# It does NOT enable the service on the first run: the ABOX stage-2 firmware
# SMC can wedge the SoC on a bad configuration, and a reboot must then come
# back clean. Asks for your PIN once (sudo on the phone).
set -euo pipefail
. "$(dirname "$0")/./lib/phone.sh"
# Current bring-up script from rootfs.sh.in (the image may carry an older one).
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
sed -n "/t2s-audio-start <<'AS'/,/^AS\$/p" "$O1S_TOOLS/../rootfs/rootfs.sh.in" | sed '1d;$d' > "$T/t2s-audio-start"
[ -s "$T/t2s-audio-start" ] || phone_fail "could not extract t2s-audio-start"
phone_run --file "$T/t2s-audio-start" speakers.sh ${1:+"$1"}
