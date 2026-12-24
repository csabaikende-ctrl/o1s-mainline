#!/bin/bash
# install-bt-address.sh - install o1s-bt-address (rootfs/o1s-bt-address) on the
# tethered phone: a stable per-device Bluetooth address, programmed at every
# boot before bluetoothd starts. Asks for your PIN.
# Check: bluetoothctl show | head -1     Log: journalctl -u o1s-bt-address
# Devices paired under the old placeholder address have to be paired again.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
PHONE=${PHONE:-user@10.21.0.2}
KEY=(-i "$HOME/.ssh/o1s_phone" -o IdentitiesOnly=yes)
scp -q "${KEY[@]}" "$ROOT/rootfs/o1s-bt-address" "$PHONE:/tmp/o1s-bt-address"
ssh -t "${KEY[@]}" "$PHONE" 'sudo sh -c "
install -m755 /tmp/o1s-bt-address /usr/local/bin/o1s-bt-address && rm -f /tmp/o1s-bt-address
cat > /etc/systemd/system/o1s-bt-address.service <<EOF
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
EOF
systemctl daemon-reload && systemctl enable o1s-bt-address.service &&
systemctl restart o1s-bt-address.service; systemctl restart bluetooth.service
journalctl -u o1s-bt-address -b --no-pager -o cat | tail -n 3
bluetoothctl show | head -n 1"'
