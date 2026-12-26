#!/bin/bash
# Phone side of the Steam installer; runs as the phone user. Needs
# phone-steam-setup.sh and gtk2/ next to it. STEAM_FEX=0 skips x86 support.
D=$(cd "$(dirname "$0")" && pwd)
STEAM_FEX=${STEAM_FEX:-1} exec bash "$D/phone-steam-setup.sh"
