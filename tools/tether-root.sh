#!/bin/bash
# tether-root.sh - serve the o1s root filesystem to the phone over USB for a
# tethered boot (tools/build-recovery.sh), and share this PC's internet.
#
#   1. waits for the phone's USB Ethernet gadget (it appears once the phone
#      boots the recovery-slot kernel: Volume Up + Power)
#   2. gives it 10.21.0.1/24 (the phone is 10.21.0.2), unmanaged by NM
#   3. serves the image with qemu-nbd on 10.21.0.1:10809, export "o1s",
#      through a qcow2 overlay: the phone's changes persist between boots in
#      artifacts/tether-overlay.qcow2 while rootfs-o1s.img stays untouched
#      (delete the overlay to start fresh)
#   4. NAT so the phone reaches the internet through this PC
# Ctrl-C undoes 2-4. Keep the phone plugged in while Linux runs on it.
#
# Needs root, qemu-img (qemu-nbd), iproute2, nftables.
# Usage: sudo tools/tether-root.sh        (IMG=artifacts/rootfs-o1s.img)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
IMG=${IMG:-$ROOT/artifacts/rootfs-o1s.img}
OVL=${OVL:-$ROOT/artifacts/tether-overlay.qcow2}
fail() { echo "tether-root: $*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || fail "run as root (sudo)"
[ -f "$IMG" ] || fail "missing $IMG"
command -v qemu-nbd >/dev/null || fail "qemu-nbd missing (pacman -S qemu-img)"
command -v nft >/dev/null || fail "nft missing (pacman -S nftables)"

[ -f "$OVL" ] || { qemu-img create -q -f qcow2 -F raw -b "$IMG" "$OVL"; echo "== new overlay $OVL"; }
# Kernel rebuilt since the last tethered boot? Bring its modules into the
# overlay first, so the flashed kernel never loads mismatched modules.
OVL="$OVL" "$ROOT/tools/sync-overlay-modules.sh"

IF=""; NBD=""; UFW=0; FWD_OLD=$(cat /proc/sys/net/ipv4/ip_forward)
cleanup() {
  set +e
  echo; echo "== cleaning up"
  [ -n "$NBD" ] && kill "$NBD" 2>/dev/null
  nft delete table ip o1s_tether 2>/dev/null
  if [ "$UFW" = 1 ]; then
    ufw delete allow in on "$IF" to 10.21.0.1 port 10809 proto tcp >/dev/null
    ufw route delete allow in on "$IF" >/dev/null
  fi
  echo "$FWD_OLD" > /proc/sys/net/ipv4/ip_forward
  if [ -n "$IF" ]; then
    [ -n "${KEEP:-}" ] && kill "$KEEP" 2>/dev/null
    ip addr del 10.21.0.1/24 dev "$IF" 2>/dev/null
    command -v nmcli >/dev/null && nmcli device set "$IF" managed yes 2>/dev/null
  fi
}
trap cleanup EXIT INT TERM

echo "== waiting for the phone's USB network (boot it with Volume Up + Power)"
# The gadget is a cdc_ncm / cdc_ether / rndis USB NIC; pick the first one.
find_if() {
  for n in /sys/class/net/*; do
    d=$(basename "$(readlink -f "$n/device/driver" 2>/dev/null)" 2>/dev/null || true)
    case "$d" in cdc_ncm|cdc_ether|rndis_host) echo "${n##*/}"; return;; esac
  done
}
while [ -z "$IF" ]; do
  IF=$(find_if)
  [ -n "$IF" ] || sleep 1
done
echo "== phone network: $IF"
command -v nmcli >/dev/null && nmcli device set "$IF" managed no 2>/dev/null || true
# NetworkManager applies "unmanaged" asynchronously and may still flush the
# interface once, and the gadget can re-enumerate while the phone's kernel
# settles: keep re-applying the address until it has held for 5 s, then keep
# a watchdog on it for as long as the server runs.
keep_addr() {
  ip link set "$IF" up 2>/dev/null || true
  ip -4 addr show dev "$IF" 2>/dev/null | grep -q 'inet 10\.21\.0\.1/' ||
    ip addr replace 10.21.0.1/24 dev "$IF" 2>/dev/null || true
}
held=0
for i in $(seq 1 60); do
  keep_addr
  if ip -4 addr show dev "$IF" 2>/dev/null | grep -q 'inet 10\.21\.0\.1/'; then
    held=$((held+1)); [ $held -ge 5 ] && break
  else held=0; fi
  sleep 1
done
[ $held -ge 5 ] || fail "could not keep 10.21.0.1 on $IF (NetworkManager still managing it?)"
# Watchdog: if the USB link drops (cable, Windows USB power saving, a usbipd
# re-attach) the NIC disappears and may come back under another name. Follow
# it and put the address back, so the phone's open NBD connection can resume,
# and log each drop: a phone that freezes right after "gone" lost its root disk.
(
  gone=0
  while sleep 2; do
    if [ ! -e "/sys/class/net/$IF" ]; then
      new=$(find_if)
      if [ -z "$new" ]; then
        [ $gone = 1 ] || echo "== $(date +%T) phone USB network gone (USB link dropped)"
        gone=1; continue
      fi
      [ "$new" = "$IF" ] || echo "== $(date +%T) phone network moved: $IF -> $new"
      IF=$new
    fi
    [ $gone = 0 ] || echo "== $(date +%T) phone USB network back on $IF"
    gone=0
    keep_addr
  done
) &
KEEP=$!

# ufw (default deny incoming/routed) would drop the phone's NBD connection
# and its forwarded traffic: allow both on the phone's USB interface only,
# for as long as this script runs.
if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q '^Status: active'; then
  ufw allow in on "$IF" to 10.21.0.1 port 10809 proto tcp comment o1s-tether >/dev/null
  ufw route allow in on "$IF" comment o1s-tether >/dev/null
  UFW=1
  echo "== ufw: allowed NBD and forwarding on $IF (removed again on exit)"
fi

UP=$(ip route show default | awk '{print $5; exit}')
echo 1 > /proc/sys/net/ipv4/ip_forward
nft -f - <<EOF
table ip o1s_tether {
  chain o1s_post { type nat hook postrouting priority srcnat; ip saddr 10.21.0.0/24 oifname != "$IF" masquerade; }
  chain o1s_forward { type filter hook forward priority filter; policy accept; }
}
EOF
echo "== internet for the phone via ${UP:-?}"

echo "== serving $IMG (overlay $OVL) on 10.21.0.1:10809 export o1s"
qemu-nbd --persistent --shared=1 --format=qcow2 --export-name=o1s --cache=writeback \
  --bind=10.21.0.1 --port=10809 "$OVL" &
NBD=$!
echo "   phone SSH once booted: ssh user@10.21.0.2   (Ctrl-C here only after shutting the phone down)"
wait "$NBD"
