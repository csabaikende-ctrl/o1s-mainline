#!/bin/bash
# Test the vibrator on the tethered phone (needs the kernel with
# o1s-haptics.fragment and the haptic DT node). Shows the driver state, then
# plays three short buzzes at rising strength through the force-feedback
# interface, then one through feedbackd. Asks for the phone user's sudo
# password once.
set -euo pipefail
KEY="$HOME/.ssh/o1s_phone"
PHONE=user@10.21.0.2
SSHOPT=(-i "$KEY" -o IdentitiesOnly=yes)
# sudo needs a terminal for its password prompt, so the phone-side part is
# copied over first instead of being piped into sudo's stdin.
T=$(mktemp)
trap 'rm -f "$T"' EXIT
cat > "$T" <<'PHONE_EOF'
echo "== kernel: $(uname -r)"
echo "== driver"
lsmod | grep -E "max77693_haptic" || modprobe max77693-haptic 2>&1 || true
dmesg | grep -iE "haptic|samsung-pwm|pwm-samsung|vib-boost|PWM QCH" | tail -8
ls /sys/class/pwm/ 2>/dev/null
EV=
for d in /sys/class/input/event*; do
  [ "$(cat $d/device/name 2>/dev/null)" = "max77693-haptic" ] && EV=/dev/input/${d##*/}
done
[ -n "$EV" ] || { echo "no max77693-haptic input device: check dmesg above"; exit 1; }
echo "== device $EV"
udevadm info -q property -n "$EV" | grep -E "FEEDBACKD_TYPE|ID_INPUT" || true
python3 -I - "$EV" <<'PY'
import fcntl, os, struct, sys, time
EVIOCSFF = 0x40304580          # _IOW('E', 0x80, struct ff_effect), 48 bytes on arm64
EVIOCRMFF = 0x40044581
EV_FF, FF_RUMBLE = 0x15, 0x50
fd = os.open(sys.argv[1], os.O_RDWR)
for pct in (40, 70, 100):
    mag = 0xFFFF * pct // 100
    # type, id(-1 = new), direction, trigger(button, interval), replay(length ms, delay)
    eff = bytearray(struct.pack("<HhHHHHH", FF_RUMBLE, -1, 0, 0, 0, 300, 0).ljust(48, b"\0"))
    struct.pack_into("<HH", eff, 16, mag, mag)
    fcntl.ioctl(fd, EVIOCSFF, eff, True)
    eid = struct.unpack_from("<h", eff, 2)[0]
    print(f"buzz {pct}% (effect {eid})", flush=True)
    os.write(fd, struct.pack("<qqHHi", 0, 0, EV_FF, eid, 1))
    time.sleep(0.6)
    fcntl.ioctl(fd, EVIOCRMFF, eid)
os.close(fd)
PY
echo "== feedbackd event (as the phone user)"
U=$(id -u user)
sudo -u user XDG_RUNTIME_DIR=/run/user/$U DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$U/bus \
  fbcli -E phone-incoming-call -t 2 2>&1 | tail -2 || true
PHONE_EOF
scp -q "${SSHOPT[@]}" "$T" "$PHONE:/tmp/o1s-test-vibrator.sh"
ssh -t "${SSHOPT[@]}" "$PHONE" 'sudo sh /tmp/o1s-test-vibrator.sh; rm -f /tmp/o1s-test-vibrator.sh'
