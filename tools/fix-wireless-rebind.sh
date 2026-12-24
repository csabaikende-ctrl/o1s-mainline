#!/bin/bash
# fix-wireless-rebind.sh - replace the broken ExecStart of
# o1s-wireless-rebind.service with rootfs/o1s-wireless-rebind, so Wi-Fi and
# the Bluetooth patch come up by themselves at every boot. Asks for your PIN.
# Log: journalctl -u o1s-wireless-rebind
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
PHONE=${PHONE:-user@10.21.0.2}
KEY=(-i "$HOME/.ssh/o1s_phone" -o IdentitiesOnly=yes)
scp -q "${KEY[@]}" "$ROOT/rootfs/o1s-wireless-rebind" "$PHONE:/tmp/o1s-wireless-rebind"
ssh -t "${KEY[@]}" "$PHONE" 'sudo sh -c "
install -m755 /tmp/o1s-wireless-rebind /usr/local/bin/o1s-wireless-rebind && rm -f /tmp/o1s-wireless-rebind
mkdir -p /etc/systemd/system/o1s-wireless-rebind.service.d
cat > /etc/systemd/system/o1s-wireless-rebind.service.d/20-fixed-rebind.conf <<EOF
[Service]
ExecStart=
ExecStart=/usr/local/bin/o1s-wireless-rebind
EOF
systemctl daemon-reload && systemctl show -p ExecStart o1s-wireless-rebind | cut -c1-120 && echo installed"'
