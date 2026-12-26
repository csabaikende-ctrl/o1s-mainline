#!/bin/bash
# Phone side of tools/fix-wireless-rebind.sh; runs as root. Needs
# o1s-wireless-rebind next to it.
set -euo pipefail
D=$(cd "$(dirname "$0")" && pwd)
install -m755 "$D/o1s-wireless-rebind" /usr/local/bin/o1s-wireless-rebind
mkdir -p /etc/systemd/system/o1s-wireless-rebind.service.d
cat > /etc/systemd/system/o1s-wireless-rebind.service.d/20-fixed-rebind.conf <<'UNIT'
[Service]
ExecStart=
ExecStart=/usr/local/bin/o1s-wireless-rebind
UNIT
systemctl daemon-reload && systemctl show -p ExecStart o1s-wireless-rebind | cut -c1-120 && echo installed
