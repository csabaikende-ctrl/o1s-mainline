#!/bin/bash
# Phone side of tools/charging/install-charging.sh; runs as root. Needs
# o1s-charge-limits, o1s-charge-limits.service and 82-o1s-charger.rules next to it.
set -euo pipefail
D=$(cd "$(dirname "$0")" && pwd)
install -m 755 "$D/o1s-charge-limits" /usr/local/bin/
install -m 644 "$D/o1s-charge-limits.service" /etc/systemd/system/
install -m 644 "$D/82-o1s-charger.rules" /etc/udev/rules.d/
systemctl daemon-reload && udevadm control --reload
systemctl enable o1s-charge-limits.service && rm -f /run/o1s-charge-limits.state
systemctl restart o1s-charge-limits.service && sync
journalctl -u o1s-charge-limits -b -o cat --no-pager | tail -2
