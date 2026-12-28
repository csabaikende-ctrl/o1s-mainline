#!/bin/bash
# test-dvfs.sh - try live CPU DVFS on the running phone, then keep it.
#
# Images built before 2026-12-28 boot with display-only cpufreq (live_dvfs=0):
# every cluster is held at its boot OPP (A55 1066, A78 1040, X1 1040 MHz),
# about a third of the X1's top speed. Live DVFS has since been validated on
# the S21 and newer images boot with it; "enable" updates an older image. The
# S21+ port runs live DVFS (synchronous ACPM requests, 5 ms settle) with
# schedutil and these ceilings; this applies the same on o1s.
#
#   tools/test-dvfs.sh on       reload the driver with live_dvfs=1 for this
#                               boot only (a reboot returns to display-only)
#   tools/test-dvfs.sh smooth   on a phone already running live DVFS: apply
#                               the floors and rate limit below only
#   tools/test-dvfs.sh enable   keep it: live_dvfs=1, floors and rate limit
#                               at every boot
#   tools/test-dvfs.sh disable  back to display-only at every boot
#
# Tuning: every transition is a synchronous ACPM request (~4 ms), so the
# default schedutil rate (7.5 ms) spent much of each frame switching and
# dropped cores to 177 MHz between frames (choppy). Floors at the old fixed
# clocks plus a 50 ms rate limit keep scaling up for load while never running
# slower than display-only mode did.
#
# If the phone hangs after "on", force a reboot (Volume Down + Power): the
# boot default is untouched until "enable". Asks for your PIN (sudo).
set -euo pipefail
. "$(dirname "$0")/./lib/phone.sh"
case "${1:-}" in
  on|smooth|enable|disable) phone_run --sudo dvfs.sh "$1" ;;
  *) sed -n '2,25p' "$0"; exit 1 ;;
esac
