#!/bin/bash
# Phone side of tools/shell-fix/install-shell-fix.sh; runs as root. Needs
# shell-select-payload.sh next to it.
set -euo pipefail
D=$(cd "$(dirname "$0")" && pwd)
U=/etc/systemd/system/denial-o1s.service
sed -i "s/^Conflicts=getty@tty7.service phosh.service\$/Conflicts=getty@tty7.service/" $U
bash "$D/shell-select-payload.sh" /
systemctl daemon-reload
grep "^Conflicts" $U
systemctl cat denial-o1s phosh --no-pager | grep -E "ConditionPathExists=/run/o1s-shell|ExecCondition"
echo fixed
