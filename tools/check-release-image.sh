#!/bin/bash
# check-release-image.sh - make sure a release image carries none of the
# builder's personal data.
#
# Collects identifying values from the personal source image (Wi-Fi names and
# keys, Tailscale state, SSH keys, password hash, machine id, Bluetooth
# pairings, git e-mail) and searches the RAW bytes of the release image for
# them, so leftovers in free space are caught too. Only the kind of value
# found is printed, never the value itself. Also checks that the personal
# files themselves are gone. No root needed (debugfs reads the images).
#
# Usage: tools/check-release-image.sh RELEASE.img [PERSONAL_SOURCE.img]
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT=${1:?usage: check-release-image.sh RELEASE.img [SOURCE.img]}
SRC=${2:-$ROOT/artifacts/native/rootfs.img}
[ -f "$OUT" ] && [ -f "$SRC" ] || { echo "missing image" >&2; exit 2; }

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
chmod 700 "$TMP"
TOK=$TMP/tokens.tsv          # kind <TAB> value, never printed
: > "$TOK"
dcat() { debugfs -R "cat $2" "$1" 2>/dev/null; }
dls()  { debugfs -R "ls $2" "$1" 2>/dev/null | tr -s ' ' '\n' | grep -vE '^\(?[0-9]+\)?$|^$|^\.\.?$' || true; }
add()  { local k=$1 v=$2; [ ${#v} -ge 6 ] && printf '%s\t%s\n' "$k" "$v" >> "$TOK"; true; }

# Wi-Fi
for f in $(dls "$SRC" /etc/NetworkManager/system-connections); do
  c=$(dcat "$SRC" "/etc/NetworkManager/system-connections/$f")
  while IFS= read -r v; do add "Wi-Fi network name" "$v"; done < <(printf '%s\n' "$c" | sed -n 's/^ssid=//p')
  while IFS= read -r v; do add "Wi-Fi password" "$v"; done < <(printf '%s\n' "$c" | sed -n 's/^psk=//p')
done
# Tailscale: every long string in its state file
for f in $(dls "$SRC" /var/lib/tailscale); do
  while IFS= read -r v; do add "Tailscale key/state" "$v"; done < <(dcat "$SRC" "/var/lib/tailscale/$f" | grep -aoE '[A-Za-z0-9+/_-]{32,}' | sort -u | head -200)
done
# SSH host keys and the authorized laptop key
for f in $(dls "$SRC" /etc/ssh | grep '^ssh_host_.*\.pub$'); do
  add "SSH host key" "$(dcat "$SRC" "/etc/ssh/$f" | awk '{print substr($2,1,60)}')"
done
while IFS= read -r v; do add "authorized SSH key" "$v"; done < <(dcat "$SRC" /home/user/.ssh/authorized_keys | awk 'NF>=2{print substr($2,1,60)}')
for k in "$HOME"/.ssh/*.pub; do [ -f "$k" ] && add "your PC's SSH key" "$(awk '{print substr($2,1,60)}' "$k")"; done
# Password hash, machine id
add "user password hash" "$(dcat "$SRC" /etc/shadow | awk -F: '$1=="user"{print $2}' | sed 's/^!//')"
add "machine id" "$(dcat "$SRC" /etc/machine-id | tr -d '\n')"
# Bluetooth pairings: device addresses and link keys
for a in $(dls "$SRC" /var/lib/bluetooth); do
  for d in $(dls "$SRC" "/var/lib/bluetooth/$a" | grep -E '^([0-9A-F]{2}:){5}[0-9A-F]{2}$'); do
    add "paired Bluetooth device" "$d"
    while IFS= read -r v; do add "Bluetooth link key" "$v"; done < <(dcat "$SRC" "/var/lib/bluetooth/$a/$d/info" | sed -n 's/^Key=//p')
  done
done
# Git e-mail of whoever builds it
e=$(git config --global user.email 2>/dev/null || true); add "your e-mail address" "$e"

grep -v $'\tuninitialized$' "$TOK" | sort -u -t$'\t' -k2,2 > "$TOK.u"; mv "$TOK.u" "$TOK"
n=$(wc -l < "$TOK")
echo "checking $(basename "$OUT") for $n personal values from $(basename "$SRC")"

bad=0
# 1. Raw byte search (covers files, metadata and free space).
cut -f2 "$TOK" > "$TMP/values"
LC_ALL=C grep -a -o -F -f "$TMP/values" "$OUT" 2>/dev/null | sort -u > "$TMP/hits" || true
if [ -s "$TMP/hits" ]; then
  bad=1
  awk -F'\t' 'NR==FNR{h[$0]=1; next} ($2 in h){print "  FOUND: " $1}' "$TMP/hits" "$TOK" | sort | uniq -c
fi

# 2. Personal files and settings that must be gone or reset.
chk() { if eval "$2"; then echo "  FOUND: $1"; bad=1; fi; }
chk "saved Wi-Fi networks" '[ -n "$(dls "$OUT" /etc/NetworkManager/system-connections)" ]'
chk "Tailscale state"      '[ -n "$(dls "$OUT" /var/lib/tailscale)" ]'
chk "Bluetooth pairings"   '[ -n "$(dls "$OUT" /var/lib/bluetooth)" ]'
chk "Droidloom user data"  '[ -n "$(dls "$OUT" /var/lib/droidloom/users)" ]'
chk "SSH host keys"        'dls "$OUT" /etc/ssh | grep -q "^ssh_host_"'
chk "SSH client/authorized keys" '[ -n "$(dls "$OUT" /home/user/.ssh)" ]'
chk "root home contents"   '[ -n "$(dls "$OUT" /root)" ]'
chk "shell history"        'dls "$OUT" /home/user | grep -q "_history$"'
chk "a password set"       'dcat "$OUT" /etc/shadow | awk -F: '"'"'($1=="user"||$1=="root") && $2!~/^[!*]/{f=1} END{exit !f}'"'"''
chk "a machine id"         '[ "$(dcat "$OUT" /etc/machine-id | tr -d "\n")" != uninitialized ]'
chk "journal logs"         '[ -n "$(dls "$OUT" /var/log/journal)" ]'
chk "no first-boot PIN setup" '! dls "$OUT" /var/lib/o1s | grep -qx needs-account'

if [ $bad = 0 ]; then
  echo "OK: no personal data found"
else
  echo "NOT CLEAN: do not share this image" >&2
  exit 1
fi
