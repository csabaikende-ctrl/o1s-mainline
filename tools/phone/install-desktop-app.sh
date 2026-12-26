#!/bin/bash
# Phone side of the small app installers (autobrightness, reboot-android);
# runs as root. Usage: install-desktop-app.sh PROGRAM DESKTOP-FILE, both next to it.
set -euo pipefail
D=$(cd "$(dirname "$0")" && pwd)
install -m755 "$D/$1" "/usr/local/bin/$1"
install -m644 "$D/$2" "/usr/share/applications/$2"
echo "installed $1"
