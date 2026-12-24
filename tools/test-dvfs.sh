#!/bin/bash
# test-dvfs.sh - try live CPU DVFS on the running phone, then keep it.
#
# The image boots with display-only cpufreq (live_dvfs=0): every cluster is
# held at its boot OPP (A55 1066, A78 1040, X1 1040 MHz), about a third of
# the X1's top speed, which caps how fast Denial can produce frames. The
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
PHONE=${PHONE:-user@10.21.0.2}
SSH=(ssh -t -i "$HOME/.ssh/o1s_phone" -o IdentitiesOnly=yes "$PHONE")
UNIT=/etc/systemd/system/t2s-cpufreq.service
DROPIN=/etc/systemd/system/t2s-cpufreq.service.d/10-live-tuning.conf
TUNE='cd /sys/devices/system/cpu/cpufreq; echo 1066000 > policy0/scaling_min_freq; echo 1040000 > policy4/scaling_min_freq; echo 1040000 > policy7/scaling_min_freq; echo 50000 > policy0/schedutil/rate_limit_us; echo 50000 > policy4/schedutil/rate_limit_us; echo 50000 > policy7/schedutil/rate_limit_us'

case "${1:-}" in
on)
  "${SSH[@]}" 'sudo sh -c "
    rmmod t2s_acpm_cpufreq || exit 1
    insmod /usr/local/lib/t2s_acpm_cpufreq.ko live_dvfs=1 || exit 1
    cd /sys/devices/system/cpu/cpufreq
    for p in policy0 policy4 policy7; do echo schedutil > \$p/scaling_governor; done
    echo 1560000 > policy0/scaling_max_freq
    echo 2288000 > policy4/scaling_max_freq
    echo 2608000 > policy7/scaling_max_freq
    $TUNE
    echo live DVFS on for this boot
  "'
  ;;
smooth)
  "${SSH[@]}" "sudo sh -c '$TUNE; echo tuned'"
  ;;
enable)
  "${SSH[@]}" "sudo sh -c \"sed -i 's/live_dvfs=0/live_dvfs=1/' $UNIT && mkdir -p ${DROPIN%/*} && printf '[Service]\\nExecStartPost=/bin/sh -c \\\"%s\\\"\\n' '$TUNE' > $DROPIN && systemctl daemon-reload && grep -o 'live_dvfs=[01]' $UNIT && cat $DROPIN\""
  ;;
disable)
  "${SSH[@]}" "sudo sed -i 's/live_dvfs=1/live_dvfs=0/' $UNIT && sudo rm -f $DROPIN && sudo systemctl daemon-reload && grep -o 'live_dvfs=[01]' $UNIT"
  ;;
*) sed -n '2,25p' "$0"; exit 1 ;;
esac
