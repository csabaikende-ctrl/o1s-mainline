#!/bin/bash
# phone-perf.sh - what the phone's display and GPU are really doing, over the
# tether, without root. Samples for SECS seconds (default 3):
#
#   display Hz   DECON0 frame-start interrupts per second. DECON0 runs in
#                MIPI command mode with hardware (TE) trigger, so this is the
#                panel's actual refresh rate, not what Denial asked for.
#   GPU jobs/s   panfrost job interrupts per second (0 = nothing rendering)
#   CPU / GPU    current clocks; Denial's CPU share
#
#   tools/phone-perf.sh [SECS]
set -euo pipefail
. "$(dirname "$0")/./lib/phone.sh"
phone_run --env "SECS=${1:-3}" perf.sh
