#!/bin/bash
# Phone side of tools/phone-perf.sh; runs as the phone user. SECS = sample time.
SECS=${SECS:-3}
irq() { awk -v n="$1" '$NF==n {s=0; for (i=2;i<NF-3;i++) s+=$i; print s}' /proc/interrupts; }
f0=$(irq x2100-frame-start); j0=$(irq panfrost-job)
sleep "$SECS"
f1=$(irq x2100-frame-start); j1=$(irq panfrost-job)
echo "display:  $(( (f1-f0)/SECS )) Hz (frame-start interrupts)"
echo "GPU:      $(( (j1-j0)/SECS )) jobs/s at $(( $(cat /sys/class/devfreq/18500000.gpu/cur_freq 2>/dev/null || echo 0) / 1000000 )) MHz"
for p in /sys/devices/system/cpu/cpufreq/policy*; do
  [ -r "$p/scaling_cur_freq" ] || continue
  printf 'CPU %-8s %4d MHz  (governor %s, max %d MHz)\n' "${p##*/}" \
    $(( $(cat $p/scaling_cur_freq)/1000 )) "$(cat $p/scaling_governor)" $(( $(cat $p/scaling_max_freq)/1000 ))
done
p=$(pgrep -x deniald || true)
if [ -n "$p" ]; then echo "deniald:  $(ps -o pcpu= -p "$p" | tr -d ' ')% CPU (100% = one core)"; fi
