#!/bin/bash
# fix-wireless-rebind.sh - replace the broken ExecStart of
# o1s-wireless-rebind.service with rootfs/o1s-wireless-rebind, so Wi-Fi and
# the Bluetooth patch come up by themselves at every boot. Asks for your PIN.
# Log: journalctl -u o1s-wireless-rebind
set -euo pipefail
. "$(dirname "$0")/./lib/phone.sh"
phone_run --sudo --file "$O1S_TOOLS/../rootfs/o1s-wireless-rebind" fix-wireless-rebind.sh
