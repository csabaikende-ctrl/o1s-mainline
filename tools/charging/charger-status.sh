#!/bin/bash
# Read-only charging status from the phone (no PIN needed).
set -euo pipefail
. "$(dirname "$0")/../lib/phone.sh"
phone_run charger-status.sh
