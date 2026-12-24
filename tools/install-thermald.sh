#!/bin/bash
# install-thermald.sh - install and start o1s-thermald (rootfs/o1s-thermald)
# on the tethered phone: CPU/GPU throttling at 70/78/85 C. Asks for your PIN.
# Log: journalctl -u o1s-thermald
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
PHONE=${PHONE:-user@10.21.0.2}
KEY=(-i "$HOME/.ssh/o1s_phone" -o IdentitiesOnly=yes)
scp -q "${KEY[@]}" "$ROOT/rootfs/o1s-thermald" "$PHONE:/tmp/o1s-thermald"
ssh -t "${KEY[@]}" "$PHONE" 'sudo sh -c "
install -m755 /tmp/o1s-thermald /usr/local/bin/o1s-thermald && rm -f /tmp/o1s-thermald
cat > /etc/systemd/system/o1s-thermald.service <<EOF
[Unit]
Description=o1s CPU/GPU thermal throttling
After=t2s-cpufreq.service o1s-gpu-devfreq.service

[Service]
ExecStart=/usr/local/bin/o1s-thermald
Restart=always

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload && systemctl enable --now o1s-thermald && systemctl is-active o1s-thermald"'
