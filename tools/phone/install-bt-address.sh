#!/bin/bash
# Phone side of tools/install-bt-address.sh; runs as root. Needs
# o1s-bt-address next to it.
set -euo pipefail
D=$(cd "$(dirname "$0")" && pwd)
install -m755 "$D/o1s-bt-address" /usr/local/bin/o1s-bt-address
cat > /etc/systemd/system/o1s-bt-address.service <<'UNIT'
[Unit]
Description=o1s stable per-device Bluetooth address
After=o1s-wireless-rebind.service
Before=bluetooth.service
ConditionPathExists=/usr/bin/btmgmt
# Only on the S21: elsewhere (QEMU) there is no BCM4375 and the wait below
# held up boot for minutes.
ConditionFirmware=device-tree-compatible(samsung,o1s)
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/bin/o1s-bt-address
TimeoutStartSec=90
[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload && systemctl enable o1s-bt-address.service
systemctl restart o1s-bt-address.service || true
systemctl restart bluetooth.service || true
journalctl -u o1s-bt-address -b --no-pager -o cat | tail -n 3
bluetoothctl show | head -n 1
