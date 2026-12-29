#!/bin/bash
# build-rootfs.sh - build a complete Arch Linux ARM + Phosh root filesystem
# image for the Galaxy S21 (o1s) on an x86_64 host.
#
# Output: artifacts/rootfs-o1s.img (ext4, label o1s-root). It is not flashed:
# tools/tether-root.sh serves it to the phone over USB (tethered boot), and
# tools/merge-native-image.sh turns it into the native /data/o1s-linux image
# that the helper app installs. Denial, Droidloom and the G78 Mesa are added
# afterwards with tools/add-denial.sh, add-droidloom.sh and add-mesa-g78.sh.
#
# Needs root (loop mount + chroot) and qemu-user-static with binfmt for
# aarch64 (Arch: qemu-user-static qemu-user-static-binfmt arch-install-scripts).
#
# Usage, from the repo root, after tools/build.sh:
#   sudo O1S_USER=user O1S_PIN=<your-pin> tools/build-rootfs.sh
#
# Environment:
#   O1S_USER      login name of the phone user (default: user)
#   O1S_PIN       numeric password for that user, also the Phosh lockscreen
#                 PIN (required; nothing is defaulted)
#   O1S_PIN_FILE  read O1S_PIN from this file instead (first line), so the PIN
#                 never appears on a command line (tools/setup.sh uses this)
#   ALARM_TAR     Arch Linux ARM aarch64 tarball
#                 (default: ../sources/alarm/ArchLinuxARM-aarch64-latest.tar.gz)
#   FW_DIR        stock vendor firmware dir (proprietary/vendor/firmware of
#                 proprietary_vendor_samsung_o1s)
#   MODROOT       staged kernel modules (make modules_install INSTALL_MOD_PATH=)
#   IMG_SIZE      image size (default 10G, sparse)
#   O1S_VNC_PASSWORD  remote-desktop (wayvnc) password; default: random,
#                 saved root-only to artifacts/vnc-password.txt
#   RESUME=1      reuse an existing image whose packages are installed and redo
#                 only the configuration steps (firmware, modules, units, user)
#   ALARM_MIRROR  pacman Server line, e.g. 'http://de3.mirror.archlinuxarm.org/$arch/$repo'
#   O1S_HEADLESS  1 = keep the upstream headless behavior instead of Phosh
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

O1S_USER=${O1S_USER:-user}
ALARM_TAR=${ALARM_TAR:-$ROOT/../sources/alarm/ArchLinuxARM-aarch64-latest.tar.gz}
FW_DIR=${FW_DIR:-$ROOT/../sources/proprietary_vendor_samsung_o1s/proprietary/vendor/firmware}
MODROOT=${MODROOT:-$ROOT/artifacts/modroot}
IMG=${IMG:-$ROOT/artifacts/rootfs-o1s.img}
IMG_SIZE=${IMG_SIZE:-10G}
O1S_HEADLESS=${O1S_HEADLESS:-0}

fail() { echo "build-rootfs: $*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || fail "run as root (sudo)"
if [ -n "${O1S_PIN_FILE:-}" ]; then
  [ -r "$O1S_PIN_FILE" ] || fail "cannot read O1S_PIN_FILE $O1S_PIN_FILE"
  IFS= read -r O1S_PIN < "$O1S_PIN_FILE" || true
fi
[ -n "${O1S_PIN:-}" ] || fail "set O1S_PIN (numeric password / lockscreen PIN)"
case "$O1S_PIN" in *[!0-9]*) fail "O1S_PIN must be digits only (Phosh lockscreen keypad)";; esac
[[ "$O1S_USER" =~ ^[a-z_][a-z0-9_-]*$ ]] || fail "invalid O1S_USER"
[ -f "$ALARM_TAR" ] || fail "missing $ALARM_TAR"
[ -d "$FW_DIR" ] || fail "missing firmware dir $FW_DIR"
[ -d "$MODROOT/lib/modules" ] || [ -d "$MODROOT/usr/lib/modules" ] || fail "missing staged modules in $MODROOT"
[ -f artifacts/Image ] || fail "run tools/build.sh first"
command -v arch-chroot >/dev/null || fail "arch-chroot missing (arch-install-scripts)"
command -v bsdtar >/dev/null || fail "bsdtar missing (libarchive)"
[ -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ] || fail "no qemu-aarch64 binfmt handler (qemu-user-static-binfmt)"

MNT=$(mktemp -d /tmp/o1s-rootfs.XXXXXX)
LOOP=""
cleanup() {
  set +e
  for m in "$MNT/proc" "$MNT/sys" "$MNT/dev" "$MNT"; do mountpoint -q "$m" && umount -R "$m"; done
  [ -n "$LOOP" ] && losetup -d "$LOOP"
  rmdir "$MNT" 2>/dev/null
}
trap cleanup EXIT

R=$MNT
ch() { arch-chroot "$R" /bin/bash -euo pipefail -c "$1"; }

if [ "${RESUME:-0}" = 1 ]; then
  [ -f "$IMG" ] || fail "RESUME=1 but $IMG does not exist"
  e2fsck -fy "$IMG" >/dev/null || [ $? -le 1 ] || fail "e2fsck failed on $IMG"
  LOOP=$(losetup --find --show "$IMG")
  mount "$LOOP" "$MNT"
  [ -f "$MNT/usr/bin/phosh-session" ] || fail "$IMG has no Phosh installed; build without RESUME"
  echo "== Resuming in $IMG (packages already installed)"
else
echo "== Creating $IMG ($IMG_SIZE, sparse ext4)"
rm -f "$IMG"
truncate -s "$IMG_SIZE" "$IMG"
mkfs.ext4 -q -L o1s-root -O ^metadata_csum_seed "$IMG"
LOOP=$(losetup --find --show "$IMG")
mount "$LOOP" "$MNT"

echo "== Extracting Arch Linux ARM"
bsdtar -xpf "$ALARM_TAR" -C "$MNT"

echo "== Pacman setup and upgrade"
grep -q '^DisableSandbox' $R/etc/pacman.conf || sed -i '/^\[options\]/a DisableSandbox' $R/etc/pacman.conf
# Optional fixed mirror (the geo-redirecting default can be very slow), e.g.
# ALARM_MIRROR='http://de3.mirror.archlinuxarm.org/$arch/$repo'
if [ -n "${ALARM_MIRROR:-}" ]; then
  printf 'Server = %s\n' "$ALARM_MIRROR" > $R/etc/pacman.d/mirrorlist
fi
ch 'pacman-key --init && pacman-key --populate archlinuxarm'
# The phone boots our own kernel from the boot partition and ignores /boot.
# Arch's generic linux-aarch64 stays installed so the same image boots in
# QEMU (tools/test-qemu.sh) for testing on a PC.
ch 'pacman -Syu --noconfirm'

echo "== Installing Phosh, GNOME apps, GPU/userspace stack"
PKGS=(
  # graphics: stock Mesa has the Mali-G78 (panfrost) model
  mesa mesa-utils vulkan-tools glmark2
  # phone shell + on-screen keyboard + GNOME session for an external DP monitor
  phosh phoc squeekboard phosh-mobile-settings gnome-shell gdm
  gnome-console nautilus gnome-text-editor gnome-calculator gnome-clocks
  gnome-weather gnome-maps gnome-software loupe gnome-control-center
  xdg-desktop-portal-gnome xdg-user-dirs firefox
  # connectivity, audio, sensors, power
  networkmanager bluez bluez-utils wpa_supplicant modemmanager
  pipewire pipewire-pulse pipewire-alsa wireplumber alsa-utils
  iio-sensor-proxy upower power-profiles-daemon
  # basics
  sudo openssh python e2fsprogs nano htop usbutils pciutils fastfetch
  # remote view of the Phosh session (tools/test-android-chroot.sh, USB/Wi-Fi VNC)
  wayvnc wlr-randr
  noto-fonts noto-fonts-emoji adwaita-icon-theme
)
ch "pacman -S --noconfirm --needed ${PKGS[*]}"
fi
# Added after the first full builds, so also installed on RESUME=1 runs.
# tailscale: reach the phone's remote desktop (wayvnc :5900) and SSH from any
# network over WireGuard, without exposing them to the internet.
ch 'pacman -S --noconfirm --needed tailscale fastfetch wf-recorder'

echo "== Firmware (from the stock vendor partition)"
FW=$R/usr/lib/firmware
mkdir -p $FW/brcm
# Wi-Fi: brcmfmac board-specific names (docs/UPSTREAM.md 2.9).
install -m644 "$FW_DIR/bcmdhd_sta.bin_b1" "$FW/brcm/brcmfmac43752-pcie.samsung,o1s.bin"
install -m644 "$FW_DIR/bcmdhd_clm.blob"   "$FW/brcm/brcmfmac43752-pcie.samsung,o1s.clm_blob"
install -m644 "$FW_DIR/nvram.txt_CS01_semco_b1" "$FW/brcm/brcmfmac43752-pcie.samsung,o1s.txt"
ln -sf "brcmfmac43752-pcie.samsung,o1s.bin" "$FW/brcm/brcmfmac43752-pcie.bin"
ln -sf "brcmfmac43752-pcie.samsung,o1s.clm_blob" "$FW/brcm/brcmfmac43752-pcie.clm_blob"
ln -sf "brcmfmac43752-pcie.samsung,o1s.txt" "$FW/brcm/brcmfmac43752-pcie.txt"
# Bluetooth: BCM4375 is not in btbcm's name table, so the driver asks for
# brcm/BCM.<board>.hcd / brcm/BCM.hcd. SEMCO module (matches the nvram above).
install -m644 "$FW_DIR/bcm4375B1_semco_sem.hcd" "$FW/brcm/BCM4375B1.hcd"
ln -sf BCM4375B1.hcd "$FW/brcm/BCM.samsung,o1s.hcd"
ln -sf BCM4375B1.hcd "$FW/brcm/BCM.hcd"
# Touchscreen + ABOX DSP.
install -m644 "$FW_DIR/y792_o1.bin" "$FW/y792_o1.bin"
for f in calliope_sram.bin calliope_dram.bin calliope_sram_2.bin calliope_dram_2.bin; do install -m644 "$FW_DIR/$f" "$FW/$f"; done

echo "== Kernel modules"
if [ -d "$MODROOT/lib/modules" ]; then cp -a "$MODROOT/lib/modules" $R/usr/lib/; else cp -a "$MODROOT/usr/lib/modules" $R/usr/lib/; fi
mkdir -p $R/usr/local/lib
cp artifacts/*.ko $R/usr/local/lib/ 2>/dev/null || true

echo "== Device configuration (units shared with rootfs/rootfs.sh.in)"
echo o1s > $R/etc/hostname
: > $R/etc/fstab
mkdir -p $R/etc/systemd/network $R/etc/ssh/sshd_config.d
rm -f $R/etc/systemd/network/20-wired.network
cat > $R/etc/systemd/network/10-usb.network <<'NET'
[Match]
Name=usb0

[Network]
Address=10.21.0.2/24
DNS=1.1.1.1
# The root filesystem can be an NBD device behind usb0 (tethered boot):
# never drop the address while networkd (re)starts or stops.
KeepConfiguration=yes

# Internet through the PC only as a fallback: Wi-Fi (metric 600) wins
# whenever it is up, so a native boot on USB still uses Wi-Fi.
[Route]
Gateway=10.21.0.1
Metric=2000
NET
printf 'PasswordAuthentication yes\n' > $R/etc/ssh/sshd_config.d/10-o1s.conf
mkdir -p $R/etc/NetworkManager/conf.d
printf '[keyfile]\nunmanaged-devices=interface-name:usb0\n' > $R/etc/NetworkManager/conf.d/10-unmanage-usb0.conf
mkdir -p $R/etc/sysctl.d
printf 'vm.swappiness=100\nvm.page-cluster=0\n' > $R/etc/sysctl.d/99-o1s-perf.conf

# Reuse the port's tested unit definitions verbatim: extract every heredoc that
# writes a systemd unit from rootfs.sh.in and run those blocks against $R.
python3 -I - "$ROOT/rootfs/rootfs.sh.in" "$ROOT/artifacts/units.sh" <<'PY'
import re, sys
src = open(sys.argv[1]).read()
keep = ('gpu-profile', 'o1s-gpu-devfreq', 'zram-setup', 't2s-cpufreq', 't2s-audio',
        't2s-nfc', 'o1s-wireless-rebind', '99-o1s-fastcharge')
out = ['set -e']
for m in re.finditer(r"cat > (\$R/\S+) <<'(\w+)'\n(.*?)\n\2\n", src, re.S):
    path, tag, body = m.groups()
    if any(k in path for k in keep):
        out.append("mkdir -p \"$(dirname %s)\"\ncat > %s <<'%s'\n%s\n%s" % (path, path, tag, body, tag))
        # The template's "chmod 755" lines are not heredocs and are not
        # copied: make extracted helper scripts executable here.
        if '/usr/local/bin/' in path or '/usr/local/sbin/' in path:
            out.append("chmod 755 %s" % path)
open(sys.argv[2], 'w').write('\n'.join(out) + '\n')
PY
R=$R bash "$ROOT/artifacts/units.sh"
rm -f "$ROOT/artifacts/units.sh"

# The rebind unit from rootfs.sh.in only re-binds a driver that is still
# attached; after a pre-rootfs probe brcmfmac lets go of the PCIe device, so
# Wi-Fi never came up on fresh images. Use the fixed script (the same drop-in
# tools/fix-wireless-rebind.sh installs on a running phone).
install -D -m755 "$ROOT/rootfs/o1s-wireless-rebind" $R/usr/local/bin/o1s-wireless-rebind
mkdir -p $R/etc/systemd/system/o1s-wireless-rebind.service.d
cat > $R/etc/systemd/system/o1s-wireless-rebind.service.d/20-fixed-rebind.conf <<'UNIT'
[Service]
ExecStart=
ExecStart=/usr/local/bin/o1s-wireless-rebind
UNIT

# Grow the root filesystem to its block device: once on first boot, and
# again whenever the Android helper app enlarged /data/o1s-linux/rootfs.img
# (it leaves grow-on-boot next to the image; the loop device already has the
# new size because the file was grown before this boot).
cat > $R/etc/systemd/system/o1s-growfs.service <<'GR'
[Unit]
Description=Grow the root filesystem to the size of its device
After=local-fs.target
ConditionPathExists=|!/var/lib/o1s/grown
ConditionPathExists=|/mnt/android-data/o1s-linux/grow-on-boot

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'd="$(findmnt -no SOURCE /)"; case "$d" in /dev/loop*) losetup -c "$d" ;; esac; resize2fs "$d" && mkdir -p /var/lib/o1s && touch /var/lib/o1s/grown && rm -f /mnt/android-data/o1s-linux/grow-on-boot'

[Install]
WantedBy=multi-user.target
GR

# Phosh renders on the panel connector of the scanout DRM device; panfrost
# is render-only. Give phoc a stable path to the KMS node.
cat > $R/etc/udev/rules.d/70-o1s-drm.rules <<'UD'
SUBSYSTEM=="drm", KERNEL=="card*", DRIVERS=="exynos2100-scanout", SYMLINK+="dri/o1s-kms", TAG+="uaccess"
# QEMU test runs (tools/test-qemu.sh): the virtio GPU plays the panel.
SUBSYSTEM=="drm", KERNEL=="card*", DRIVERS=="virtio_gpu", SYMLINK+="dri/o1s-kms", TAG+="uaccess"
UD
mkdir -p $R/etc/phosh
cat > $R/etc/phosh/phoc.ini <<'PH'
[core]
xwayland=true

# 1080x2400 6.2" AMOLED
[output:DSI-1]
scale = 2.5
PH

# Drop the stock alarm account first so the desktop user gets uid 1000.
ch "id -u alarm >/dev/null 2>&1 && userdel -r alarm 2>/dev/null; true"
ch "id -u '$O1S_USER' >/dev/null 2>&1 || useradd -m -u 1000 -G wheel,video,audio,input,network,rfkill -s /bin/bash '$O1S_USER'"
printf '%s:%s\n' "$O1S_USER" "$O1S_PIN" | arch-chroot $R chpasswd
# Lock the stock alarm/root logins (their passwords are public defaults).
ch 'passwd -l root; userdel -r alarm 2>/dev/null || true'
printf '%%wheel ALL=(ALL:ALL) ALL\n' > $R/etc/sudoers.d/10-wheel
chmod 440 $R/etc/sudoers.d/10-wheel

if [ "$O1S_HEADLESS" = 1 ]; then
  ch 'systemctl set-default multi-user.target'
  touch $R/etc/o1s-headless
else
  # Arch's phosh package ships only the wayland-session entry, not the
  # upstream autologin unit, so install one (modelled on upstream
  # data/phosh.service). Phosh starts locked unless given --unlocked, so the
  # PIN lockscreen is the first thing shown.
  rm -f $R/etc/systemd/system/phosh.service.d/10-o1s.conf   # old drop-in; keep add-denial's 20-o1s-shell.conf
  cat > $R/usr/local/bin/o1s-kms-env <<'KE'
#!/bin/sh
# Writes /run/o1s-kms.env: WLR_DRM_DEVICES for phoc, DENIAL_DRM_DEVICE and
# DENIAL_RENDER_DEVICE for Denial. Waits up to 30 s for the panel to probe.
out=/run/o1s-kms.env
card=
i=0
while [ $i -lt 30 ] && [ -z "$card" ]; do
  for pref in DSI ''; do
    for c in /sys/class/drm/card[0-9]*-${pref}*; do
      [ -e "$c" ] || continue
      card=${c##*/}; card=${card%%-*}; break 2
    done
  done
  [ -n "$card" ] || { i=$((i + 1)); sleep 1; }
done
render=
for r in /sys/class/drm/renderD*; do
  [ -e "$r/device/driver" ] || continue
  case "$(basename "$(readlink -f "$r/device/driver")")" in
    panfrost|panthor) render=/dev/dri/${r##*/}; break;;
  esac
done
{
  [ -n "$card" ] && printf 'WLR_DRM_DEVICES=/dev/dri/%s\nDENIAL_DRM_DEVICE=/dev/dri/%s\n' "$card" "$card"
  [ -n "$render" ] && printf 'DENIAL_RENDER_DEVICE=%s\n' "$render"
} > "$out"
exit 0
KE
  chmod 755 $R/usr/local/bin/o1s-kms-env
  cat > $R/etc/systemd/system/phosh.service <<PS
[Unit]
Description=Phosh phone shell (autologin of $O1S_USER, starts locked)
Requires=systemd-user-sessions.service
After=systemd-user-sessions.service dbus.socket systemd-udev-settle.service
Wants=dbus.socket
Conflicts=getty@tty7.service
Before=graphical.target
ConditionPathExists=/dev/tty0

[Service]
Type=simple
User=$O1S_USER
WorkingDirectory=~
PAMName=phosh
TTYPath=/dev/tty7
TTYReset=yes
TTYVHangup=yes
TTYVTDisallocate=yes
StandardInput=tty-fail
StandardOutput=journal
StandardError=journal
UtmpIdentifier=tty7
UtmpMode=user
Environment=XDG_SESSION_TYPE=wayland
# Pick the KMS card at start: the one with a connector (DSI panel first).
# Panfrost is render-only and has none; in QEMU the virtio GPU is chosen.
ExecStartPre=+/usr/local/bin/o1s-kms-env
EnvironmentFile=-/run/o1s-kms.env
# Bring tty7 to the front: nothing else switches VTs, so the panel would
# otherwise keep showing the tty1 getty.
ExecStartPre=+/usr/bin/chvt 7
ExecStart=/usr/bin/phosh-session
Restart=always
RestartSec=3

[Install]
WantedBy=graphical.target
PS

  # Remote desktop: wayvnc serves the Phosh (phoc) session on port 5900 with
  # password auth over RSA-AES encryption (TigerVNC, bVNC, AVNC, RealVNC...).
  VNCPW=${O1S_VNC_PASSWORD:-}
  if [ -z "$VNCPW" ]; then
    # finite input: no SIGPIPE under pipefail
    VNCPW=$(head -c 48 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | cut -c1-12)
    (umask 077; printf '%s\n' "$VNCPW" > "$ROOT/artifacts/vnc-password.txt")
    chown --reference="$ROOT/artifacts" "$ROOT/artifacts/vnc-password.txt" 2>/dev/null || true
  fi
  case "$VNCPW" in *[[:space:]]*) fail "O1S_VNC_PASSWORD must not contain spaces";; esac
  H=$R/home/$O1S_USER
  mkdir -p $H/.config/wayvnc $H/.config/systemd/user/graphical-session.target.wants
  [ -f $H/.config/wayvnc/rsa_key.pem ] || ssh-keygen -q -t rsa -b 3072 -m PEM -N '' -f $H/.config/wayvnc/rsa_key.pem
  rm -f $H/.config/wayvnc/rsa_key.pem.pub
  # TLS (VeNCrypt) as well: most Android VNC apps lack RSA-AES, and neatvnc's
  # Apple-DH path (relax_encryption) aborts on some clients, so never enable it.
  [ -f $H/.config/wayvnc/tls_cert.pem ] || (umask 077; openssl req -x509 -newkey rsa:3072 -nodes -days 3650 \
      -keyout $H/.config/wayvnc/tls_key.pem -out $H/.config/wayvnc/tls_cert.pem -subj "/CN=o1s" 2>/dev/null)
  cat > $H/.config/wayvnc/config <<VC
address=0.0.0.0
port=5900
enable_auth=true
username=$O1S_USER
password=$VNCPW
rsa_private_key_file=/home/$O1S_USER/.config/wayvnc/rsa_key.pem
certificate_file=/home/$O1S_USER/.config/wayvnc/tls_cert.pem
private_key_file=/home/$O1S_USER/.config/wayvnc/tls_key.pem
VC
  chmod 600 $H/.config/wayvnc/config $H/.config/wayvnc/rsa_key.pem $H/.config/wayvnc/tls_key.pem
  cat > $H/.config/systemd/user/wayvnc.service <<'WV'
[Unit]
Description=Remote desktop (VNC) for the Phosh session
PartOf=graphical-session.target
After=graphical-session.target
ConditionEnvironment=WAYLAND_DISPLAY

[Service]
ExecStart=/usr/bin/wayvnc -L info --render-cursor
Restart=on-failure
RestartSec=5

[Install]
WantedBy=graphical-session.target
WV
  ln -sf ../wayvnc.service $H/.config/systemd/user/graphical-session.target.wants/wayvnc.service
  # Give the home folder back to the user from the host side, by number: the
  # files above were created by root, and a chown run inside the emulated
  # chroot was seen leaving directories owned by root (WSL build), which made
  # Denial fail to write ~/.config/denial. Then check that nothing was missed.
  UIDGID=$(awk -F: -v u="$O1S_USER" '$1==u{print $3":"$4}' "$R/etc/passwd")
  [ -n "$UIDGID" ] || fail "no passwd entry for $O1S_USER"
  chown -R "$UIDGID" "$H"
  LEFT=$(find "$H" ! -uid "${UIDGID%%:*}" -print -quit)
  [ -z "$LEFT" ] || fail "$LEFT is still not owned by $O1S_USER"
  ch 'systemctl set-default graphical.target; systemctl enable phosh.service; systemctl disable gdm.service 2>/dev/null || true'
fi

# The same image boots in QEMU for testing: keep the S21-only hardware units
# (GPU OPP pin, ACPM cpufreq, out-of-tree modules, USB gadget console) off
# anywhere but on the phone's device tree.
for u in gpu-profile o1s-gpu-devfreq t2s-cpufreq o1s-wireless-rebind t2s-audio t2s-nfc serial-getty@ttyGS0; do
  mkdir -p "$R/etc/systemd/system/$u.service.d"
  printf '[Unit]\nConditionFirmware=device-tree-compatible(samsung,o1s)\n' > "$R/etc/systemd/system/$u.service.d/10-o1s-only.conf"
done

# zram is built into the phone kernel but a module in Arch's generic kernel.
mkdir -p $R/etc/systemd/system/zram-setup.service.d
printf '[Service]\nExecStartPre=-/usr/bin/modprobe zram\n' > $R/etc/systemd/system/zram-setup.service.d/10-modprobe.conf

# Host keys in the image itself: otherwise every fresh tether overlay (and
# every reflash) generates new ones and SSH reports a changed host key.
ch 'ssh-keygen -A >/dev/null'

ch 'systemctl enable sshd systemd-networkd NetworkManager bluetooth o1s-growfs zram-setup \
    gpu-profile o1s-gpu-devfreq t2s-cpufreq o1s-wireless-rebind serial-getty@ttyGS0 \
    iio-sensor-proxy power-profiles-daemon tailscaled 2>&1 | grep -v "^Created symlink" || true'
# Speakers are tested on the S21 (o1s): on by default. NFC is compile-tested
# only: shipped, kept off.
ch 'systemctl enable t2s-audio 2>&1 | grep -v "^Created symlink" || true'
ch 'systemctl disable t2s-nfc 2>/dev/null || true'
ch 'pacman -Scc --noconfirm >/dev/null'

sync
echo "== Done: $IMG"
du -h --apparent-size "$IMG"; du -h "$IMG"
