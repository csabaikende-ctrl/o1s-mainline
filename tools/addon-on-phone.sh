#!/bin/bash
# addon-on-phone.sh - run an add-on installer on the booted phone instead of
# on the build PC: natively on ARM, so much faster than qemu-user emulation.
#
#   tools/addon-on-phone.sh denial
#   tools/addon-on-phone.sh droidloom [--no-gapps]
#
# The installer is copied to the phone over SSH and run there with LIVE=1, so
# it changes the phone's running root filesystem. On a tethered boot those
# changes land in artifacts/tether-overlay.qcow2 and the base image is left
# alone, so the overlay does not have to be deleted. The phone needs internet
# (tether-root.sh shares the PC's connection). Asks for the phone user's sudo
# password once. Reboot the phone afterwards.
set -euo pipefail
cd "$(dirname "$0")"

KEY=${KEY:-$HOME/.ssh/o1s_phone}
PHONE=${PHONE:-user@10.21.0.2}
SSHOPT=(-i "$KEY" -o IdentitiesOnly=yes -o ConnectTimeout=10)
fail() { echo "addon-on-phone: $*" >&2; exit 1; }

NAME=${1:-}
case "$NAME" in
  denial)    FILES=(add-denial.sh shell-fix/shell-select-payload.sh) ;;
  droidloom) FILES=(add-droidloom.sh) ;;
  *) fail "usage: $0 denial | droidloom [--no-gapps]" ;;
esac
shift
for a in "$@"; do
  case "$NAME:$a" in
    droidloom:--no-gapps) ;;
    *) fail "unknown option for $NAME: $a" ;;
  esac
done

[ -f "$KEY" ] || fail "no SSH key $KEY (see docs/WSL.md, section 5, or set KEY=)"
ssh "${SSHOPT[@]}" "$PHONE" true 2>/dev/null || fail "cannot reach $PHONE over SSH (is the phone booted and tether-root.sh running?)"
[ "$(ssh "${SSHOPT[@]}" "$PHONE" uname -m)" = aarch64 ] || fail "$PHONE is not the ARM phone"

# Private directory on the phone, removed again when this script ends.
DIR=$(ssh "${SSHOPT[@]}" "$PHONE" 'mktemp -d "$HOME/.o1s-addon.XXXXXX"')
case "$DIR" in */.o1s-addon.*) ;; *) fail "unexpected directory from the phone: $DIR" ;; esac
trap 'ssh "${SSHOPT[@]}" "$PHONE" "rm -rf -- \"$DIR\"" 2>/dev/null || true' EXIT

ssh "${SSHOPT[@]}" "$PHONE" "mkdir -p \"$DIR/tools/shell-fix\""
for f in "${FILES[@]}"; do
  scp -q "${SSHOPT[@]}" "$f" "$PHONE:$DIR/tools/$f"
done

echo "== running add-$NAME.sh on the phone (it asks for the phone's sudo password)"
ARGS=""
for a in "$@"; do ARGS="$ARGS $(printf '%q' "$a")"; done
ssh -t "${SSHOPT[@]}" "$PHONE" "sudo env LIVE=1 bash \"$DIR/tools/add-$NAME.sh\"$ARGS"
echo "== done. Reboot the phone to use it: ssh -t -i $KEY $PHONE sudo reboot"
