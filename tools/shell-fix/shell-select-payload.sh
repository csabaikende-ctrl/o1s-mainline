#!/bin/bash
# Install the boot-time shell choice into a root filesystem: shell-select-payload.sh <root>
#
# Denial and Phosh both own tty7 (StandardInput=tty-fail). systemd takes that
# tty for every command of the unit, ExecCondition included, so when both units
# started together the loser's condition failed at the STDIN step. If Denial
# lost, that counted as a crash and its OnFailure dropped the phone to Phosh.
# Now o1s-shell-select (no tty) decides once, before either shell starts, and
# each shell only checks a file in /run (ConditionPathExists, done by systemd).
set -euo pipefail
R=${1:?usage: shell-select-payload.sh <root>}
[ -x "$R/usr/local/bin/o1s-shell-is" ] || { echo "no o1s-shell-is in $R: run add-denial.sh first"; exit 1; }

install -d "$R/usr/local/bin" "$R/etc/systemd/system/denial-o1s.service.d" "$R/etc/systemd/system/phosh.service.d"
cat > "$R/usr/local/bin/o1s-shell-select" <<'SS'
#!/bin/sh
# Record which shell runs this boot: /run/o1s-shell/denial or /run/o1s-shell/phosh.
mkdir -p /run/o1s-shell
rm -f /run/o1s-shell/denial /run/o1s-shell/phosh
for s in denial phosh; do
  /usr/local/bin/o1s-shell-is "$s" && : > "/run/o1s-shell/$s"
done
ls /run/o1s-shell
SS
chmod 755 "$R/usr/local/bin/o1s-shell-select"

cat > "$R/etc/systemd/system/o1s-shell-select.service" <<'SU'
[Unit]
Description=Choose the phone shell for this boot (Denial or Phosh)
DefaultDependencies=no
After=local-fs.target
Before=denial-o1s.service phosh.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/bin/o1s-shell-select
SU

for s in denial phosh; do
  u=denial-o1s; [ $s = phosh ] && u=phosh
  cat > "$R/etc/systemd/system/$u.service.d/10-o1s-shell-select.conf" <<SD
[Unit]
Wants=o1s-shell-select.service
After=o1s-shell-select.service
ConditionPathExists=/run/o1s-shell/$s
SD
done
# The old tty-holding ExecCondition lines go.
rm -f "$R/etc/systemd/system/phosh.service.d/20-o1s-shell.conf"
sed -i '/^ExecCondition=\/usr\/local\/bin\/o1s-shell-is denial$/d' "$R/etc/systemd/system/denial-o1s.service"

cat > "$R/etc/systemd/system/o1s-shell-fallback.service" <<'FB'
[Unit]
Description=Fall back to Phosh after Denial failed to start

[Service]
Type=oneshot
ExecStart=/usr/bin/touch /run/o1s-denial-failed
ExecStart=/usr/local/bin/o1s-shell-select
ExecStart=/usr/bin/systemctl --no-block start phosh.service
FB
echo "shell select installed in $R"
