#!/bin/bash
# Fix how the phone picks its shell at boot. Asks for your PIN once. Takes
# effect at the next boot; nothing changes while Denial runs.
#  1. Remove "phosh.service" from denial-o1s.service's Conflicts=: with it,
#     choosing Phosh (/etc/o1s-shell = phosh) started no shell at all.
#  2. Choose the shell in o1s-shell-select.service instead of in each shell's
#     ExecCondition, which needed tty7 and could make Denial fail at the STDIN
#     step when Phosh's check held the tty, dropping the phone to Phosh.
set -euo pipefail
. "$(dirname "$0")/../lib/phone.sh"
phone_run --sudo --file "$O1S_TOOLS/shell-fix/shell-select-payload.sh" shell-fix.sh
