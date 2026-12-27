#!/bin/bash
# Install Steam (Valve's native ARM64 client) on the phone while it runs
# Linux (tethered or native). Asks for your PIN for sudo on the phone.
# Needs about 3-4 GB of space and 30-60 minutes (gtk2 is compiled once).
#   tools/steam/install-steam.sh            client + x86 support (FEX RootFS)
#   STEAM_FEX=0 tools/steam/install-steam.sh   native ARM64 games only
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
PHONE=${PHONE:-user@10.21.0.2}
KEY=(-i "$HOME/.ssh/o1s_phone" -o IdentitiesOnly=yes)
ssh "${KEY[@]}" "$PHONE" 'rm -rf /tmp/o1s-steam && mkdir -p /tmp/o1s-steam'
scp -q -r "${KEY[@]}" "$HERE/phone-steam-setup.sh" "$HERE/o1s-fex-vk" "$HERE/gtk2" "$PHONE:/tmp/o1s-steam/"
ssh -t "${KEY[@]}" "$PHONE" "STEAM_FEX=${STEAM_FEX:-1} bash /tmp/o1s-steam/phone-steam-setup.sh; rc=\$?; rm -rf /tmp/o1s-steam; exit \$rc"
