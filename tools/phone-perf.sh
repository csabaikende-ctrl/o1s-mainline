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
PHONE=${PHONE:-user@10.21.0.2}
SECS=${1:-3}
ssh -i "$HOME/.ssh/o1s_phone" -o IdentitiesOnly=yes "$PHONE" "SECS=$SECS sh -s" <<'EOF'
irq() { awk -v n="$1" '$NF==n {s=0; for (i=2;i<NF-3;i++) s+=$i; print s}' /proc/interrupts; }
f0=$(irq x2100-frame-start); j0=$(irq panfrost-job)
sleep "$SECS"
f1=$(irq x2100-frame-start); j1=$(irq panfrost-job)
echo "display:  $(( (f1-f0)/SECS )) Hz (frame-start interrupts)"
echo "GPU:      $(( (j1-j0)/SECS )) jobs/s at $(( $(cat /sys/class/devfreq/18500000.gpu/cur_freq 2>/dev/null || echo 0) / 1000000 )) MHz"
for p in /sys/devices/system/cpu/cpufreq/policy*; do
  printf 'CPU %-8s %4d MHz  (governor %s, max %d MHz)\n' "${p##*/}" \
    $(( $(cat $p/scaling_cur_freq)/1000 )) "$(cat $p/scaling_governor)" $(( $(cat $p/scaling_max_freq)/1000 ))
done
p=$(pgrep -x deniald || true)
[ -n "$p" ] && echo "deniald:  $(ps -o pcpu= -p "$p" | tr -d ' ')% CPU (100% = one core)"
EOF
