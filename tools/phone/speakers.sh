#!/bin/bash
# Phone side of tools/test-speakers.sh; runs as the phone user (uses sudo).
# Needs t2s-audio-start next to it. Usage: speakers.sh [enable]
set -e
D=$(cd "$(dirname "$0")" && pwd)
if [ "${1:-}" = enable ]; then
  sudo install -m755 "$D/t2s-audio-start" /usr/local/bin/t2s-audio-start
  sudo sed -i "s|^ExecStart=.*|ExecStart=/usr/local/bin/t2s-audio-start|" /etc/systemd/system/t2s-audio.service
  sudo systemctl daemon-reload && sudo systemctl enable t2s-audio && echo "== speakers enabled at boot"
  exit 0
fi
echo "== bringing up audio (sudo)"
sudo sh "$D/t2s-audio-start"
echo "== sound cards"; cat /proc/asound/cards
echo "== kernel messages"; sudo dmesg | grep -iE "abox|cs35l41|calliope|t2s-audio|asoc|snd" | tail -25
echo "== PipeWire sinks"; wpctl status 2>/dev/null | sed -n "/Sinks:/,/Sources:/p" | head -8
echo "== playing a 2 s test tone at 30% (listen to the bottom speaker)"
wpctl set-volume @DEFAULT_AUDIO_SINK@ 0.3 2>/dev/null || true
# pw-play, not speaker-test: speaker-test through the ALSA plugin with a 2 ms
# period underruns on its own and crackles even when the speaker path is clean.
python3 -c "import math,struct,wave
w=wave.open('/tmp/o1s-tone.wav','wb'); w.setnchannels(2); w.setsampwidth(2); w.setframerate(48000)
w.writeframes(b''.join(struct.pack('<hh',v,v) for v in (int(0.3*32767*math.sin(2*math.pi*440*i/48000)) for i in range(96000))))
w.close()"
timeout 4 pw-play /tmp/o1s-tone.wav || echo "(pw-play failed)"
rm -f /tmp/o1s-tone.wav
echo "== done: did you hear it?"
