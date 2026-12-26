#!/bin/bash
# Phone side of tools/install-thermald.sh; runs as root. Needs o1s-thermald
# next to it.
set -euo pipefail
D=$(cd "$(dirname "$0")" && pwd)
install -m755 "$D/o1s-thermald" /usr/local/bin/o1s-thermald
cat > /etc/systemd/system/o1s-thermald.service <<'UNIT'
[Unit]
Description=o1s CPU/GPU thermal throttling
After=t2s-cpufreq.service o1s-gpu-devfreq.service
[Service]
ExecStart=/usr/local/bin/o1s-thermald
Restart=always
[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload && systemctl enable --now o1s-thermald && systemctl is-active o1s-thermald
