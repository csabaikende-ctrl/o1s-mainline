#!/bin/bash
# audio-debug.sh - capture what the ABOX playback path does during a short
# test tone, for diagnosing crackle. Asks for your PIN once (to arm the
# driver's position log); plays a 2 s, 440 Hz tone at 30 % volume.
# Output: ~/audio-debug.txt on the laptop.
set -euo pipefail
. "$(dirname "$0")/./lib/phone.sh"
PRM=/sys/module/snd_soc_exynos2100_abox2/parameters
ssh -t "${SSHOPT[@]}" "$PHONE" "sudo sh -c 'echo 24 > $PRM/pos_log' && echo armed"
OUT="$HOME/audio-debug.txt"
ssh "${SSHOPT[@]}" "$PHONE" 'bash -s' < "$O1S_TOOLS/phone/audio-capture.sh" > "$OUT" 2>&1
echo "saved $OUT"
