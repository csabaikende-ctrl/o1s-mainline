#!/bin/bash
# Install the charger current service on the phone (asks for the PIN once).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
KEY=~/.ssh/o1s_phone; PHONE=user@10.21.0.2
scp -q -i "$KEY" "$HERE/o1s-charge-limits" "$HERE/o1s-charge-limits.service" "$HERE/82-o1s-charger.rules" "$PHONE:/tmp/"
ssh -t -i "$KEY" "$PHONE" "sudo sh -c '
  install -m 755 /tmp/o1s-charge-limits /usr/local/bin/ &&
  install -m 644 /tmp/o1s-charge-limits.service /etc/systemd/system/ &&
  install -m 644 /tmp/82-o1s-charger.rules /etc/udev/rules.d/ &&
  systemctl daemon-reload && udevadm control --reload &&
  systemctl enable o1s-charge-limits.service && rm -f /run/o1s-charge-limits.state &&
  systemctl restart o1s-charge-limits.service && sync &&
  journalctl -u o1s-charge-limits -b -o cat --no-pager | tail -2'"
