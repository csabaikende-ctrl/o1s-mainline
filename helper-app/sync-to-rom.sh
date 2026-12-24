#!/bin/bash
# Copy the helper app into the o1s device tree (device/samsung/o1s/linux-helper).
# The makefile hooks (device.mk / BoardConfig.mk snippets) are added once.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
DEV=${DEV:-$HOME/rom/device/samsung/o1s}
DST=$DEV/linux-helper
[ -f "$DEV/device.mk" ] || { echo "no device tree at $DEV" >&2; exit 1; }
mkdir -p "$DST"
rsync -a --delete --exclude '*.snippet' "$HERE/rom/" "$DST/"
rsync -a --delete "$HERE/app/" "$DST/app/"
rsync -a --delete "$HERE/helper/" "$DST/helper/"
grep -q S21LinuxHelper "$DEV/device.mk" || cat "$HERE/rom/device.mk.snippet" >> "$DEV/device.mk"
grep -q linux-helper/sepolicy "$DEV/BoardConfig.mk" || cat "$HERE/rom/BoardConfig.mk.snippet" >> "$DEV/BoardConfig.mk"
echo "synced to $DST"
