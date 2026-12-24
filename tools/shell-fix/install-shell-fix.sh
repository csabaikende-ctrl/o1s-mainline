#!/bin/bash
# Fix how the phone picks its shell at boot. Asks for your PIN once. Takes
# effect at the next boot; nothing changes while Denial runs.
#  1. Remove "phosh.service" from denial-o1s.service's Conflicts=: with it,
#     choosing Phosh (/etc/o1s-shell = phosh) started no shell at all.
#  2. Choose the shell in o1s-shell-select.service instead of in each shell's
#     ExecCondition, which needed tty7 and could make Denial fail at the STDIN
#     step when Phosh's check held the tty, dropping the phone to Phosh.
set -euo pipefail
PHONE=${PHONE:-user@10.21.0.2}
KEY=(-i "$HOME/.ssh/o1s_phone" -o IdentitiesOnly=yes)
D=$(cd "$(dirname "$0")" && pwd)
scp -q "${KEY[@]}" "$D/shell-select-payload.sh" "$PHONE:/tmp/shell-select-payload.sh"
ssh -t "${KEY[@]}" "$PHONE" 'U=/etc/systemd/system/denial-o1s.service
sudo sh -c "sed -i \"s/^Conflicts=getty@tty7.service phosh.service\$/Conflicts=getty@tty7.service/\" $U &&
bash /tmp/shell-select-payload.sh / && systemctl daemon-reload && rm -f /tmp/shell-select-payload.sh" &&
grep "^Conflicts" $U && systemctl cat denial-o1s phosh --no-pager | grep -E "ConditionPathExists=/run/o1s-shell|ExecCondition" && echo fixed'
