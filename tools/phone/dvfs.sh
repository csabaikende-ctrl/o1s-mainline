#!/bin/bash
# Phone side of tools/test-dvfs.sh; runs as root. Usage: dvfs.sh on|smooth|enable|disable
set -euo pipefail
UNIT=/etc/systemd/system/t2s-cpufreq.service
DROPIN=/etc/systemd/system/t2s-cpufreq.service.d/10-live-tuning.conf
TUNE='cd /sys/devices/system/cpu/cpufreq; echo 1066000 > policy0/scaling_min_freq; echo 1040000 > policy4/scaling_min_freq; echo 1040000 > policy7/scaling_min_freq; echo 50000 > policy0/schedutil/rate_limit_us; echo 50000 > policy4/schedutil/rate_limit_us; echo 50000 > policy7/schedutil/rate_limit_us'
case "${1:-}" in
on)
  rmmod t2s_acpm_cpufreq
  insmod /usr/local/lib/t2s_acpm_cpufreq.ko live_dvfs=1
  cd /sys/devices/system/cpu/cpufreq
  for p in policy0 policy4 policy7; do echo schedutil > $p/scaling_governor; done
  echo 1560000 > policy0/scaling_max_freq
  echo 2288000 > policy4/scaling_max_freq
  echo 2608000 > policy7/scaling_max_freq
  sh -c "$TUNE"
  echo "live DVFS on for this boot" ;;
smooth)
  sh -c "$TUNE"; echo tuned ;;
enable)
  sed -i 's/live_dvfs=0/live_dvfs=1/' $UNIT
  mkdir -p "${DROPIN%/*}"
  printf '[Service]\nExecStartPost=/bin/sh -c "%s"\n' "$TUNE" > $DROPIN
  systemctl daemon-reload
  grep -o 'live_dvfs=[01]' $UNIT; cat $DROPIN ;;
disable)
  sed -i 's/live_dvfs=1/live_dvfs=0/' $UNIT
  rm -f $DROPIN
  systemctl daemon-reload
  grep -o 'live_dvfs=[01]' $UNIT ;;
*) echo "usage: dvfs.sh on|smooth|enable|disable" >&2; exit 1 ;;
esac
