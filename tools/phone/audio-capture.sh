#!/bin/bash
# Phone side of tools/audio-debug.sh (capture part); runs as the phone user.
export XDG_RUNTIME_DIR=/run/user/$(id -u)
before=$(dmesg | wc -l)
wpctl set-volume @DEFAULT_AUDIO_SINK@ 0.3
timeout 4 speaker-test -D default -t sine -f 440 -l 1 -p 2000 >/dev/null 2>&1 || true
sleep 1
echo "== kernel log during the tone"
dmesg | tail -n +$((before + 1)) | grep -E "abox|cs35l41|uaif" | cut -c1-220
echo "== position reads: $(dmesg | tail -n +$((before + 1)) | grep -c 'pos: status')"
echo "== playback starts (one per stream restart): $(dmesg | tail -n +$((before + 1)) | grep -c 'pos: status .* hw 0$')"
echo "== pipewire sink"
pw-dump 2>/dev/null | grep -E '"(audio.rate|audio.format|api.alsa.period-size|api.alsa.headroom|clock.quantum)"' | sort | uniq -c | head
cat /proc/asound/card0/pcm0p/sub0/hw_params 2>/dev/null
