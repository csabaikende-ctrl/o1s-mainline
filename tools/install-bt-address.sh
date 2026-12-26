#!/bin/bash
# install-bt-address.sh - install o1s-bt-address (rootfs/o1s-bt-address) on the
# tethered phone: a stable per-device Bluetooth address, programmed at every
# boot before bluetoothd starts. Asks for your PIN.
# Check: bluetoothctl show | head -1     Log: journalctl -u o1s-bt-address
# Devices paired under the old placeholder address have to be paired again.
set -euo pipefail
. "$(dirname "$0")/./lib/phone.sh"
phone_run --sudo --file "$O1S_TOOLS/../rootfs/o1s-bt-address" install-bt-address.sh
