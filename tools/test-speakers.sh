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
ROOT=$(cd "$(dirname "$0")/.." && pwd)
PHONE=${PHONE:-user@10.21.0.2}
SSH=(ssh -t -i "$HOME/.ssh/o1s_phone" -o IdentitiesOnly=yes "$PHONE")
SCP=(scp -q -i "$HOME/.ssh/o1s_phone" -o IdentitiesOnly=yes)

# Current bring-up script from rootfs.sh.in (the image may carry an older one).
T=$(mktemp); trap 'rm -f "$T"' EXIT
sed -n "/t2s-audio-start <<'AS'/,/^AS\$/p" "$ROOT/rootfs/rootfs.sh.in" | sed '1d;$d' > "$T"
[ -s "$T" ] || { echo "could not extract t2s-audio-start"; exit 1; }
"${SCP[@]}" "$T" "$PHONE:/tmp/t2s-audio-start"

if [ "${1:-}" = enable ]; then
  "${SSH[@]}" 'sudo install -m755 /tmp/t2s-audio-start /usr/local/bin/t2s-audio-start &&
    sudo sed -i "s|^ExecStart=.*|ExecStart=/usr/local/bin/t2s-audio-start|" /etc/systemd/system/t2s-audio.service &&
    sudo systemctl daemon-reload && sudo systemctl enable t2s-audio && echo "== speakers enabled at boot"'
  exit 0
fi

"${SSH[@]}" 'set -e
echo "== bringing up audio (sudo)"
sudo sh /tmp/t2s-audio-start
echo "== sound cards"; cat /proc/asound/cards
echo "== kernel messages"; sudo dmesg | grep -iE "abox|cs35l41|calliope|t2s-audio|asoc|snd" | tail -25
echo "== PipeWire sinks"; wpctl status 2>/dev/null | sed -n "/Sinks:/,/Sources:/p" | head -8
echo "== playing a 2 s test tone at 30% (listen to the bottom speaker)"
wpctl set-volume @DEFAULT_AUDIO_SINK@ 0.3 2>/dev/null || true
# pw-play, not speaker-test: speaker-test through the ALSA plugin with a 2 ms
# period underruns on its own and crackles even when the speaker path is clean.
python3 -c "import math,struct,wave
w=wave.open(\"/tmp/o1s-tone.wav\",\"wb\"); w.setnchannels(2); w.setsampwidth(2); w.setframerate(48000)
w.writeframes(b\"\".join(struct.pack(\"<hh\",v,v) for v in (int(0.3*32767*math.sin(2*math.pi*440*i/48000)) for i in range(96000))))
w.close()"
timeout 4 pw-play /tmp/o1s-tone.wav || echo "(pw-play failed)"
rm -f /tmp/o1s-tone.wav
echo "== done: did you hear it?"'
