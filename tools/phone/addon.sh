#!/bin/bash
# Phone side of the add-on installers (tools/windows/o1s.ps1 addon); runs as
# root. Needs tools/add-NAME.sh (and tools/shell-fix/ for denial) next to it.
# Usage: addon.sh denial | droidloom [--no-gapps]
set -euo pipefail
D=$(cd "$(dirname "$0")" && pwd)
N=${1:?add-on name}; shift
case "$N" in denial|droidloom) ;; *) echo "unknown add-on: $N" >&2; exit 1 ;; esac
LIVE=1 bash "$D/tools/add-$N.sh" "$@"
