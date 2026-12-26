#!/bin/bash
# install-thermald.sh - install and start o1s-thermald (rootfs/o1s-thermald)
# on the tethered phone: CPU/GPU throttling at 70/78/85 C. Asks for your PIN.
# Log: journalctl -u o1s-thermald
set -euo pipefail
. "$(dirname "$0")/./lib/phone.sh"
phone_run --sudo --file "$O1S_TOOLS/../rootfs/o1s-thermald" install-thermald.sh
