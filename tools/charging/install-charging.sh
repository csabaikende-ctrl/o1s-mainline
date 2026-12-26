#!/bin/bash
# Install the charger current service on the phone (asks for the PIN once).
set -euo pipefail
. "$(dirname "$0")/../lib/phone.sh"
C=$O1S_TOOLS/charging
phone_run --sudo --file "$C/o1s-charge-limits" --file "$C/o1s-charge-limits.service" --file "$C/82-o1s-charger.rules" install-charging.sh
