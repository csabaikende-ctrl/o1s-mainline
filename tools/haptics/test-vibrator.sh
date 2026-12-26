#!/bin/bash
# Test the vibrator on the tethered phone (needs the kernel with
# o1s-haptics.fragment and the haptic DT node). Shows the driver state, then
# plays three short buzzes at rising strength through the force-feedback
# interface, then one through feedbackd. Asks for the phone user's sudo
# password once.
set -euo pipefail
. "$(dirname "$0")/../lib/phone.sh"
phone_run --sudo test-vibrator.sh
