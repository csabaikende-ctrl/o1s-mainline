#!/bin/bash
# setup.sh - set up the whole S21 (o1s) Linux build on this PC, from nothing
# to flashable images, in one go:
#
#   1. checks the PC (Linux or WSL2, Arch Linux) and fixes what it can:
#      missing packages, pacman keys, ARM64 binfmt, systemd in WSL
#   2. asks everything up front: Linux or WSL, your PIN, tethered or native,
#      the root image size (tethered), which add-ons
#   3. gets the sources: Linux v7.4 + this port's patches, Arch Linux ARM,
#      and your own phone's boot/recovery/firmware (adb, or paths you give)
#   4. builds the kernel, the recovery image(s) and the root image, adds
#      Denial, Droidloom and the G78 Mesa (GPU), and checks the result
#   5. prints what to flash and how to boot
#
# It can be stopped and started again: finished steps are skipped (their
# markers are in artifacts/setup/). Answers are kept in artifacts/setup/answers
# (never the PIN). Start over with --reset.
#
# Nothing is ever flashed: the last step tells you which file to load into
# Brokkr's AP slot. The phone is only read from (adb), never written.
#
# Usage, from the repo root:
#   tools/setup.sh            full setup (asks questions, then builds)
#   tools/setup.sh finish     after the phone's first Linux boot: SSH key,
#                             sensor hub, thermal throttling, Wi-Fi rebind fix,
#                             Bluetooth address
#   tools/setup.sh finish --all   the same plus Steam and Vulkan (PanVK)
#   tools/setup.sh check      only the PC checks and fixes
#   tools/setup.sh --reset    forget answers and finished steps, then set up
#
# Answers can be given ahead (for scripts and tests; anything unset is asked):
#   SETUP_HOST=linux|wsl  SETUP_MODE=tethered|native  SETUP_SIZE=32G
#   SETUP_ADDONS="denial droidloom gapps mesa"  O1S_PIN_FILE=file-with-pin
#   SETUP_BOOT=path|adb  SETUP_RECOVERY=path|adb  SETUP_FIRMWARE=dir|adb
#   SETUP_WIN_TETHER=windows|wsl   (set by tools/windows/setup.ps1)
#   SETUP_YES=1   take the default for every yes/no question
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
ST=$ROOT/artifacts/setup
ANS=$ST/answers
LOGS=$ST/logs
mkdir -p "$ST" "$LOGS"

c_b=$'\033[1m'; c_g=$'\033[32m'; c_y=$'\033[33m'; c_r=$'\033[31m'; c_0=$'\033[0m'
say()  { printf '%s\n' "$*"; }
head1(){ printf '\n%s== %s%s\n' "$c_b" "$*" "$c_0"; }
ok()   { printf '  %sok%s    %s\n' "$c_g" "$c_0" "$*"; }
note() { printf '  %s->%s    %s\n' "$c_y" "$c_0" "$*"; }
die()  { printf '\n%ssetup: %s%s\n' "$c_r" "$*" "$c_0" >&2; exit 1; }

# ---- input (from the terminal, also when stdin is a pipe) ----
TTY=/dev/tty
{ : < /dev/tty; } 2>/dev/null || TTY=/dev/stdin
OUT=/dev/tty
{ : > /dev/tty; } 2>/dev/null || OUT=/dev/stderr
ask() { # ask VAR "question" default
  local __v=$1 __q=$2 __d=${3:-} __r
  if [ -n "${!__v:-}" ]; then return; fi
  printf '%s%s%s%s ' "$c_b" "$__q" "$c_0" "${__d:+ [$__d]}" > $OUT
  IFS= read -r __r < $TTY || { [ -n "$__r" ] || die "no answer (input closed)"; }
  printf -v "$__v" '%s' "${__r:-$__d}"
}
yesno() { # yesno "question" y|n -> exit status
  local q=$1 d=$2 r
  if [ "${SETUP_YES:-0}" = 1 ]; then [ "$d" = y ]; return; fi
  while :; do
    r=; ask r "$q (y/n)" "$d"
    case "$r" in y|Y|yes|s|S|sim) return 0;; n|N|no|nao|não) return 1;; esac
  done
}
choose() { # choose VAR "question" default option...
  local __v=$1 q=$2 d=$3; shift 3
  local r
  while :; do
    r=${!__v:-}
    [ -n "$r" ] || ask r "$q ($(IFS=/; echo "$*"))" "$d"
    for o in "$@"; do [ "$r" = "$o" ] && { printf -v "$__v" '%s' "$r"; return; }; done
    say "  please answer one of: $*"; printf -v "$__v" '%s' ''
  done
}

# ---- privileges ----
if [ "$(id -u)" = 0 ]; then SUDO=(); else SUDO=(sudo); fi
as_root() { "${SUDO[@]}" "$@"; }

save_answer() { # save_answer KEY VALUE (never the PIN)
  local k=$1 v=$2
  touch "$ANS"; sed -i "/^$k=/d" "$ANS"; printf '%s=%q\n' "$k" "$v" >> "$ANS"
}
if [ "${1:-}" = --reset ]; then rm -f "$ST"/done.* "$ANS"; say "forgot all answers and finished steps"; shift; fi
[ -f "$ANS" ] && . "$ANS"

done_mark() { [ -f "$ST/done.$1" ]; }
mark_done() { date -Is > "$ST/done.$1"; }

# run_step NAME "what" command...: logged to artifacts/setup/logs/NAME.log,
# skipped when already done, stops setup with the log tail when it fails.
run_step() {
  local name=$1 what=$2; shift 2
  head1 "$what"
  if done_mark "$name"; then ok "already done ($(cat "$ST/done.$name"))"; return 0; fi
  local log=$LOGS/$name.log t0=$SECONDS
  say "  log: $log"
  "$@" 2>&1 | tee "$log"
  local rc=${PIPESTATUS[0]}
  if [ "$rc" != 0 ]; then
    printf '\n%sstep "%s" failed (exit %s). Last lines of %s:%s\n' "$c_r" "$what" "$rc" "$log" "$c_0"
    tail -n 15 "$log" | sed 's/^/    /'
    say ""
    say "Fix the problem above, then run tools/setup.sh again: it continues from this step."
    exit 1
  fi
  mark_done "$name"
  ok "done in $(( (SECONDS - t0) / 60 )) min"
}

# ===================================================================
# PC checks and fixes
# ===================================================================
IS_WSL=0; grep -qi microsoft /proc/version 2>/dev/null && IS_WSL=1

PKGS=(base-devel git clang lld llvm aarch64-linux-gnu-gcc dtc python bc cpio kmod
      libelf openssl pahole perl libarchive xz lz4 curl gnupg e2fsprogs
      qemu-img qemu-user-static qemu-user-static-binfmt arch-install-scripts
      rust rust-src rust-bindgen android-tools openssh nftables iproute2 usbutils)

check_and_fix_pc() {
  head1 "This PC"
  if [ $IS_WSL = 1 ]; then ok "WSL2 ($(uname -r))"; else ok "Linux ($(uname -r))"; fi
  command -v pacman >/dev/null || die "this setup needs Arch Linux (pacman). On Windows, tools/windows/setup.ps1 installs Arch in WSL for you."
  [ "$(uname -m)" = x86_64 ] || die "build on an x86_64 PC (this is $(uname -m))"
  if [ ${#SUDO[@]} -gt 0 ]; then
    command -v sudo >/dev/null || die "sudo is missing and you are not root. As root run: pacman -S sudo, then add yourself to sudoers"
    say "  some steps need root: sudo may ask for your PC password now"
    sudo -v || die "sudo did not work"
    # Keep sudo's timestamp fresh during the long build.
    ( while kill -0 $$ 2>/dev/null; do sudo -n -v 2>/dev/null; sleep 60; done ) &
  fi

  case "$ROOT" in
    /mnt/[a-z]/*) die "the repo is on a Windows drive ($ROOT). Builds break there (file modes, symlinks) and are very slow. Clone it inside WSL: cd ~ && git clone https://github.com/csabaikende-ctrl/o1s-mainline.git";;
  esac

  if [ $IS_WSL = 1 ] && [ "$(ps -p 1 -o comm= 2>/dev/null)" != systemd ]; then
    note "systemd is off in WSL (needed for ARM64 emulation and loop devices): turning it on"
    if grep -q '^\[boot\]' /etc/wsl.conf 2>/dev/null; then
      as_root sed -i '/^\[boot\]/,/^\[/{/^systemd=/d}' /etc/wsl.conf
      as_root sed -i 's/^\[boot\]$/[boot]\nsystemd=true/' /etc/wsl.conf
    else
      printf '\n[boot]\nsystemd=true\n' | as_root tee -a /etc/wsl.conf >/dev/null
    fi
    say ""
    say "WSL must restart once. In PowerShell run:   wsl --shutdown"
    say "then open WSL again and run tools/setup.sh again (it continues)."
    exit 3
  fi

  local free; free=$(df -Pk "$ROOT" | awk 'NR==2{print int($4/1048576)}')
  if [ "$free" -lt 40 ]; then
    note "only $free GB free here; the kernel build plus images want about 40 GB (more for a big root image)"
    yesno "continue anyway?" n || die "free some space and run tools/setup.sh again"
  else
    ok "$free GB free"
  fi

  if ! as_root test -s /etc/pacman.d/gnupg/pubring.gpg && ! as_root test -s /etc/pacman.d/gnupg/pubring.kbx; then
    note "pacman keyring not set up: initializing it"
    as_root pacman-key --init && as_root pacman-key --populate archlinux || die "pacman-key failed"
  fi

  local missing=()
  for p in "${PKGS[@]}"; do pacman -Qq "$p" >/dev/null 2>&1 || missing+=("$p"); done
  if [ ${#missing[@]} -gt 0 ]; then
    note "installing ${#missing[@]} packages: ${missing[*]}"
    as_root pacman -Syu --needed --noconfirm "${PKGS[@]}" || die "package install failed (see above)"
  fi
  ok "all build packages installed"

  if [ ! -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ]; then
    note "ARM64 emulation (binfmt) not registered: starting it"
    [ -e /proc/sys/fs/binfmt_misc/register ] || as_root mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc 2>/dev/null
    as_root systemctl restart systemd-binfmt 2>/dev/null
    [ -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ] || die "ARM64 binfmt still missing: is qemu-user-static-binfmt installed and systemd running?"
  fi
  ok "ARM64 emulation (binfmt)"

  if ! as_root losetup -f >/dev/null 2>&1; then
    as_root modprobe loop 2>/dev/null
    as_root losetup -f >/dev/null 2>&1 || die "no loop devices (needed to build the root image)"
  fi
  ok "loop devices"

  if [ -z "$(git config --global user.email 2>/dev/null)" ]; then
    ok "git works without an identity here (patches use a fixed one)"
  fi

  :
}

# The full check-host.sh run, after the questions: when the tethered boot runs
# from Windows itself, WSL's USB/NBD/NAT lines do not matter.
host_check() {
  head1 "Full host check (tools/check-host.sh)"
  local blocking='FAIL'
  [ "${SETUP_WIN_TETHER:-}" = windows ] && blocking='FAIL.*(missing|rust-src)'
  as_root env CROSS_USER="${CROSS_USER:-aarch64-linux-gnu-}" "$ROOT/tools/check-host.sh" | tee "$LOGS/check-host.log"
  if grep -Eq "$blocking" "$LOGS/check-host.log"; then
    # Install whatever check-host names, once, then check again.
    local more; more=$(grep -o 'pacman -S [a-z0-9+_.-]*' "$LOGS/check-host.log" | awk '{print $3}' | sort -u)
    if [ -n "$more" ]; then
      note "installing what the check asked for: $more"
      # shellcheck disable=SC2086
      as_root pacman -S --needed --noconfirm $more
      as_root env CROSS_USER="${CROSS_USER:-aarch64-linux-gnu-}" "$ROOT/tools/check-host.sh" | tee "$LOGS/check-host.log"
    fi
    grep -Eq "$blocking" "$LOGS/check-host.log" && die "the host check still fails (above). Fix those lines and run tools/setup.sh again."
  fi
  if grep -q FAIL "$LOGS/check-host.log"; then
    note "the tethered-boot lines that fail above only matter for tethering through WSL; you tether from Windows"
  fi
  ok "host check passed"
}

# ===================================================================
# questions (all asked before the long build starts)
# ===================================================================
PIN_DIR=
cleanup() { [ -n "$PIN_DIR" ] && { shred -u "$PIN_DIR/pin" 2>/dev/null; rm -rf "$PIN_DIR"; }; }
trap cleanup EXIT

ask_questions() {
  head1 "Questions (asked now, so the build can run on its own afterwards)"

  local det=linux; [ $IS_WSL = 1 ] && det=wsl
  choose SETUP_HOST "Is this a normal Linux PC or WSL on Windows?" "$det" linux wsl
  if [ "$SETUP_HOST" != "$det" ]; then
    note "you said $SETUP_HOST but this looks like $det; continuing as $det"
    SETUP_HOST=$det
  fi
  save_answer SETUP_HOST "$SETUP_HOST"
  if [ "$SETUP_HOST" = wsl ]; then
    choose SETUP_WIN_TETHER "Tethered boot from Windows itself (no usbipd, recommended) or through WSL (usbipd)?" windows windows wsl
    save_answer SETUP_WIN_TETHER "$SETUP_WIN_TETHER"
  fi

  say ""
  say "  Tethered: Linux boots with Volume Up + Power while the phone is plugged into"
  say "            this PC, which holds the Linux disk. Android is not touched."
  say "  Native:   Linux lives on the phone (/data/o1s-linux), no PC needed after"
  say "            install. Needs a ROM without metadata encryption (see docs/ROM.md)."
  choose SETUP_MODE "Tethered or native?" tethered tethered native
  save_answer SETUP_MODE "$SETUP_MODE"

  if [ "$SETUP_MODE" = tethered ]; then
    local free; free=$(df -Pk "$ROOT" | awk 'NR==2{print int($4/1048576)}')
    say ""
    say "  The tethered Linux disk is a file on this PC; it only takes the space"
    say "  that is really used, up to the size you pick. $free GB are free here."
    while :; do
      ask SETUP_SIZE "Linux storage size in GB (16, 32, 64, ...)" 32
      SETUP_SIZE=${SETUP_SIZE%[Gg]}
      case "$SETUP_SIZE" in ''|*[!0-9]*) say "  a number of GB, please"; SETUP_SIZE=; continue;; esac
      [ "$SETUP_SIZE" -ge 12 ] || { say "  at least 12 GB (the system with add-ons is about 9 GB)"; SETUP_SIZE=; continue; }
      if [ "$SETUP_SIZE" -gt "$free" ]; then
        note "$SETUP_SIZE GB is more than the $free GB free now; it works while the disk is not full"
        yesno "use $SETUP_SIZE GB anyway?" n || { SETUP_SIZE=; continue; }
      fi
      break
    done
    save_answer SETUP_SIZE "$SETUP_SIZE"
  else
    note "native: the size is picked on the phone, in the S21 Linux Helper app"
  fi

  if [ -z "${SETUP_ADDONS+x}" ]; then
    SETUP_ADDONS=""
    say ""
    yesno "Add Denial (the phone shell; Phosh stays as fallback)?" y && SETUP_ADDONS+=" denial"
    if yesno "Add Droidloom (Android apps)?" y; then
      SETUP_ADDONS+=" droidloom"
      yesno "  with Google Play (Play Store and services)?" y && SETUP_ADDONS+=" gapps"
    fi
    yesno "Build the G78 GPU driver (Mesa)? Without it everything is drawn by the CPU. Takes several hours." y && SETUP_ADDONS+=" mesa"
  fi
  save_answer SETUP_ADDONS "$SETUP_ADDONS"

  if ! done_mark rootfs; then
    PIN_DIR=$(mktemp -d); chmod 700 "$PIN_DIR"
    if [ -n "${O1S_PIN_FILE:-}" ]; then
      install -m 600 "$O1S_PIN_FILE" "$PIN_DIR/pin"
    else
      say ""
      say "  Your PIN is the phone's login password, lock screen PIN and sudo password."
      say "  Digits only (the lock screen has a number pad), 4 to 16 of them."
      say "  It is used only for this build and never saved by setup."
      local p1 p2
      while :; do
        printf '%sNew PIN:%s ' "$c_b" "$c_0" > $OUT; IFS= read -rs p1 < $TTY || die "no PIN given (input closed)"; echo > $OUT
        case "$p1" in ''|*[!0-9]*) say "  digits only"; continue;; esac
        [ ${#p1} -ge 4 ] && [ ${#p1} -le 16 ] || { say "  4 to 16 digits"; continue; }
        printf '%sSame PIN again:%s ' "$c_b" "$c_0" > $OUT; IFS= read -rs p2 < $TTY || die "no PIN given (input closed)"; echo > $OUT
        [ "$p1" = "$p2" ] && break
        say "  the two PINs differ, again"
      done
      printf '%s\n' "$p1" > "$PIN_DIR/pin"; chmod 600 "$PIN_DIR/pin"
      p1=; p2=
    fi
  fi
}

# ===================================================================
# sources
# ===================================================================
# os.archlinuxarm.org's HTTPS certificate does not match its name, so the
# download is trusted through the tarball's GPG signature instead, checked
# against the Arch Linux ARM Build System key pinned by fingerprint.
ALARM_URLS="https://fl.us.mirror.archlinuxarm.org/os http://os.archlinuxarm.org/os"
ALARM_NAME=ArchLinuxARM-aarch64-latest.tar.gz
ALARM_KEY=68B3537F39A313B3E574D06777193F152BDBE6A6
ALARM_TAR=${ALARM_TAR:-$ROOT/../sources/alarm/ArchLinuxARM-aarch64-latest.tar.gz}
STOCK=${STOCK:-$ROOT/reference/boot-lineage.img}
BASE=${BASE:-$ROOT/reference/recovery-lineage.img}
FW_DIR=${FW_DIR:-$ROOT/artifacts/stock-firmware}

step_kernel_source() {
  set -e
  if [ ! -f linux/Makefile ]; then
    git clone --depth 1 --branch v7.4 https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git linux
  fi
  if [ "$(git -C linux rev-parse --abbrev-ref HEAD 2>/dev/null)" = o1s-7.4 ] && [ -z "$(git -C linux status --porcelain --untracked-files=no 2>/dev/null | head -1)" ]; then
    echo "linux/ is already on o1s-7.4 with no local changes: re-applying the patches to be sure"
  fi
  tools/apply-kernel-patches.sh
}

alarm_verify() { # alarm_verify <tarball>: good signature by the pinned key
  local g out
  g=$(mktemp -d); chmod 700 "$g"
  GNUPGHOME=$g gpg -q --batch --keyserver hkps://keyserver.ubuntu.com --recv-keys "$ALARM_KEY" >/dev/null 2>&1 \
    || GNUPGHOME=$g gpg -q --batch --keyserver hkps://keys.openpgp.org --recv-keys "$ALARM_KEY" >/dev/null 2>&1
  out=$(GNUPGHOME=$g gpg --batch --status-fd 1 --verify "$1.sig" "$1" 2>/dev/null)
  rm -rf "$g"
  # VALIDSIG's last field is the primary key fingerprint.
  printf '%s\n' "$out" | awk -v k="$ALARM_KEY" '$2=="VALIDSIG" && $NF==k {f=1} END {exit !f}'
}

step_alarm() {
  set -e
  mkdir -p "$(dirname "$ALARM_TAR")"
  if [ -s "$ALARM_TAR" ] && [ -s "$ALARM_TAR.sig" ] && alarm_verify "$ALARM_TAR"; then
    echo "Arch Linux ARM tarball already here, signature good"; return 0
  fi
  local u
  for u in $ALARM_URLS; do
    echo "downloading from $u"
    curl -fL --retry 3 -o "$ALARM_TAR.part" "$u/$ALARM_NAME" || continue
    curl -fsSL --retry 3 -o "$ALARM_TAR.sig" "$u/$ALARM_NAME.sig" || continue
    mv "$ALARM_TAR.part" "$ALARM_TAR"
    if alarm_verify "$ALARM_TAR"; then echo "signature good (Arch Linux ARM Build System, $ALARM_KEY)"; return 0; fi
    echo "BAD or missing signature from $u: deleting the download"
    rm -f "$ALARM_TAR" "$ALARM_TAR.sig"
  done
  echo "could not get a correctly signed Arch Linux ARM tarball"; return 1
}

fw_ok() {
  local f
  for f in bcmdhd_sta.bin_b1 bcmdhd_clm.blob nvram.txt_CS01_semco_b1 bcm4375B1_semco_sem.hcd \
           y792_o1.bin calliope_sram.bin calliope_dram.bin calliope_sram_2.bin calliope_dram_2.bin; do
    [ -s "$FW_DIR/$f" ] || return 1
  done
}

is_android_img() { [ -s "$1" ] && [ "$(head -c 8 "$1" 2>/dev/null)" = "ANDROID!" ]; }

# ask_img VAR "what" default: a path to an Android image, or "adb".
ask_img() {
  local __v=$1 what=$2 def=$3 r
  while :; do
    r=; ask r "Where is your stock $what? (path, or adb to copy it from the phone)" "$def"
    r=${r/#\~/$HOME}
    if [ "$r" = adb ]; then printf -v "$__v" adb; return; fi
    if is_android_img "$r"; then printf -v "$__v" '%s' "$(readlink -f "$r")"; return; fi
    if [ -e "$r" ]; then say "  $r is not an Android boot image (no ANDROID! header)"
    else say "  no file $r"; fi
  done
}

get_stock_files() {
  head1 "Your phone's own files (boot, recovery, firmware, sensor hub)"
  say "  These come from YOUR phone: nothing proprietary is shipped. To copy them"
  say "  with adb, boot the phone into Lineage, turn on USB debugging and"
  say "  Developer options > Rooted debugging, and plug it in."
  local d pull=""
  d=adb; is_android_img "$STOCK" && d=$STOCK
  if [ -n "${SETUP_BOOT:-}" ]; then STOCK=$SETUP_BOOT; else ask_img STOCK "boot image (BOOT partition, boot.img)" "$d"; fi
  d=adb; is_android_img "$BASE" && d=$BASE
  if [ -n "${SETUP_RECOVERY:-}" ]; then BASE=$SETUP_RECOVERY; else ask_img BASE "recovery image (RECOVERY partition, recovery.img)" "$d"; fi
  [ "$STOCK" = adb ] || [ "$BASE" = adb ] && pull+=" images"

  if fw_ok; then ok "firmware: $FW_DIR"
  else
    local f=${SETUP_FIRMWARE:-}
    while [ -z "$f" ]; do
      ask f "Folder with the stock firmware files (vendor/firmware), or adb" adb
      if [ "$f" != adb ]; then FW_DIR=${f/#\~/$HOME}; fw_ok || { say "  firmware files missing in $FW_DIR (list: firmware/README.md)"; f=; }; fi
    done
    [ "$f" = adb ] && { FW_DIR=$ROOT/artifacts/stock-firmware; pull+=" firmware"; }
  fi

  if [ -s artifacts/android-lhd-root/bin/lhd ]; then ok "sensor hub runtime"
  elif [ -n "$pull" ] || yesno "Copy the sensor hub runtime (rotation, auto-brightness) from the phone with adb?" y; then
    pull+=" lhd"
  else
    note "no sensor hub runtime: rotation and auto-brightness stay off until tools/pull-stock-files.sh lhd"
  fi

  if [ -n "$pull" ]; then
    local adb=adb
    # In WSL the phone is on Windows' USB: use Windows' adb.exe unless WSL sees it.
    if [ $IS_WSL = 1 ] && command -v adb.exe >/dev/null && ! lsusb 2>/dev/null | grep -qi '04e8:'; then adb=adb.exe; fi
    local part
    for part in $pull; do
      run_step "pull-$part" "copy $part from the phone (adb)" env ADB="$adb" tools/pull-stock-files.sh "$part"
    done
    [ "$STOCK" = adb ] && STOCK=$ROOT/reference/boot-lineage.img
    [ "$BASE" = adb ] && BASE=$ROOT/reference/recovery-lineage.img
  fi
  is_android_img "$STOCK" || die "boot image $STOCK is missing or not an Android image"
  is_android_img "$BASE" || die "recovery image $BASE is missing or not an Android image"
  ok "boot image: $STOCK"
  ok "recovery image: $BASE"
  save_answer STOCK "$STOCK"; save_answer BASE "$BASE"; save_answer FW_DIR "$FW_DIR"
}

# ===================================================================
# builds
# ===================================================================
has_addon() { case " $SETUP_ADDONS " in *" $1 "*) return 0;; esac; return 1; }

step_rootfs() {
  set -e
  [ -n "$PIN_DIR" ] && [ -s "$PIN_DIR/pin" ] || { echo "no PIN given (run tools/setup.sh again)"; exit 1; }
  if [ -f artifacts/tether-overlay.qcow2 ]; then
    echo "artifacts/tether-overlay.qcow2 exists: a phone has already booted this image."
    echo "Rebuilding would throw its changes away. Move the overlay away first if you really want that."
    exit 1
  fi
  local size=10G; [ "$SETUP_MODE" = tethered ] && size=${SETUP_SIZE}G
  as_root env O1S_USER=user O1S_PIN_FILE="$PIN_DIR/pin" FW_DIR="$FW_DIR" ALARM_TAR="$ALARM_TAR" \
    IMG_SIZE="$size" "$ROOT/tools/build-rootfs.sh"
}

step_grow() { set -e; as_root "$ROOT/tools/grow-image.sh" "${SETUP_SIZE}G"; }

step_ssh_key() {
  set -e
  mkdir -p ~/.ssh && chmod 700 ~/.ssh
  [ -f ~/.ssh/o1s_phone ] || ssh-keygen -q -t ed25519 -N "" -C "o1s-phone" -f ~/.ssh/o1s_phone
  ls -l ~/.ssh/o1s_phone.pub
}

do_build() {
  run_step kernel-source "Linux v7.4 source + o1s patches" step_kernel_source
  run_step busybox "busybox for the boot initramfs" tools/build-busybox.sh
  run_step kernel "kernel, modules and device tree (about 30-90 min)" \
    env KERNEL_LLVM=1 STOCK="$STOCK" tools/build.sh
  if [ "$SETUP_MODE" = tethered ]; then
    run_step recovery-tethered "tethered recovery image" env BASE="$BASE" tools/build-recovery.sh
  else
    run_step recovery-native "native recovery image" env BASE="$BASE" O1S_ROOT=data tools/build-recovery.sh
  fi
  run_step alarm "download Arch Linux ARM (signature checked)" step_alarm
  run_step rootfs "root image: Arch Linux ARM + Phosh (about 1 hour)" step_rootfs
  if has_addon denial; then run_step denial "add Denial" as_root "$ROOT/tools/add-denial.sh"; fi
  if has_addon droidloom; then
    if has_addon gapps; then run_step droidloom "add Droidloom + Google Play" as_root "$ROOT/tools/add-droidloom.sh"
    else run_step droidloom "add Droidloom" as_root "$ROOT/tools/add-droidloom.sh" --no-gapps; fi
  fi
  if has_addon mesa; then run_step mesa "G78 GPU driver (Mesa, several hours)" as_root "$ROOT/tools/add-mesa-g78.sh"; fi
  if [ "$SETUP_MODE" = tethered ]; then
    run_step grow "grow the root image to ${SETUP_SIZE} GB" step_grow
  else
    run_step native-image "native image for the helper app" tools/merge-native-image.sh
  fi
  run_step ssh-key "SSH key for reaching the phone" step_ssh_key
}

summary() {
  head1 "Finished"
  if [ "$SETUP_MODE" = tethered ]; then
    cat <<EOF
  Flash (once): open Brokkr (https://github.com/Gabriel2392/Brokkr), put the
  phone in download mode, load this file into the AP slot ONLY and flash:
      $ROOT/artifacts/odin/o1s-recovery-tethered.tar.md5
  Normal power-on still starts Android. Undo: tools/build-recovery.sh --restore-tar.

  Boot Linux: plug the phone into this PC and start the disk server
EOF
    if [ "${SETUP_WIN_TETHER:-}" = windows ]; then
      say "      in PowerShell (as administrator):  .\\tools\\windows\\o1s.ps1 tether"
    else
      say "      sudo tools/tether-root.sh"
    fi
    cat <<EOF
  then hold Volume Up + Power on the phone. Log in with your PIN.

  After the first boot, with the disk server still running, in a second
  terminal: tools/setup.sh finish   (SSH key, sensor hub, thermal, Wi-Fi, Bluetooth)
EOF
  else
    local nimg=$ROOT/artifacts/native/rootfs.img ngib=? nfree="twice the image size + 1"
    if [ -f "$nimg" ]; then
      ngib=$(( ($(stat -c %s "$nimg") + 1073741823) / 1073741824 ))
      nfree=$(( ngib * 2 + 1 ))
    fi
    cat <<EOF
  Phone copy (shrunk to its data + 2 GB, ${ngib} GB):
      $nimg
      $ROOT/artifacts/native/recovery-o1s-native.img
  The ROM must be built without metadata encryption (docs/ROM.md).

  1. Boot Android, turn on USB debugging, plug the phone in and copy both:
       adb push "$nimg" "$ROOT/artifacts/native/recovery-o1s-native.img" /sdcard/Download/
     The phone needs about $nfree GB free while installing (the app copies
     rootfs.img into its own folder; delete the one in Download afterwards).
  2. In the S21 Linux Helper app:
       Install Linux       pick rootfs.img, then how much storage Linux gets
       Flash Linux kernel  pick recovery-o1s-native.img (it backs up your
                           recovery first; or flash
                           $ROOT/artifacts/odin/o1s-recovery-native.tar.md5
                           with Brokkr, AP slot only)
       Quickboot to Linux
  More: docs/USER-GUIDE.md, "Native install".
  After the first boot: tools/setup.sh finish (with the phone on USB or Wi-Fi).
EOF
  fi
  say ""
  say "  Logs of every step: $LOGS"
}

# ===================================================================
# finish: things that are installed on the running phone
# ===================================================================
do_finish() {
  head1 "Finishing on the running phone"
  local phone=${PHONE:-user@10.21.0.2}
  ssh -o ConnectTimeout=5 -o BatchMode=yes -o StrictHostKeyChecking=accept-new -i ~/.ssh/o1s_phone "$phone" true 2>/dev/null \
    || {
      say "  copying your SSH key to the phone: type your PIN when asked"
      [ -f ~/.ssh/o1s_phone ] || step_ssh_key
      ssh-copy-id -o StrictHostKeyChecking=accept-new -i ~/.ssh/o1s_phone.pub "$phone" || die "cannot reach $phone (is the phone booted into Linux and the disk server running?)"
    }
  ok "SSH to $phone works"
  say "  the installers ask for the phone's sudo password: that is your PIN"
  if [ -s artifacts/android-lhd-root/bin/lhd ] && [ -f linux/drivers/sensorhub/brcm/broadcom-sensorhub.ko ]; then
    tools/sensorhub/install-sensorhub.sh || note "sensor hub install failed (see above)"
  else
    note "skipping the sensor hub: no runtime (tools/pull-stock-files.sh lhd) or module"
  fi
  tools/install-thermald.sh || note "thermal throttling install failed"
  # Images built before 2026-12-27 have the old rebind unit, which never
  # brings Wi-Fi up after the pre-rootfs probe; harmless on newer images.
  tools/fix-wireless-rebind.sh || note "Wi-Fi/Bluetooth rebind fix failed"
  tools/install-bt-address.sh || note "Bluetooth address service install failed"
  if [ "${1:-}" = --all ]; then
    head1 "Steam (native ARM64 client + x86 support, 30-60 min)"
    tools/steam/install-steam.sh || note "Steam install failed (see above)"
    head1 "Vulkan (PanVK v9, built on the phone, 30-60 min)"
    { tools/build-panvk-v9.sh deps && tools/build-panvk-v9.sh build && tools/build-panvk-v9.sh follow \
        && tools/build-panvk-v9.sh install; } || note "Vulkan build/install failed (tools/build-panvk-v9.sh status)"
  fi
  ok "done; reboot the phone once so everything starts cleanly"
}

# ===================================================================
case "${1:-}" in
  finish) do_finish "${2:-}"; exit 0 ;;
  check) check_and_fix_pc; host_check; exit 0 ;;
  ""|setup) ;;
  -h|--help) sed -n '2,/^set -uo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
  *) die "unknown command $1 (tools/setup.sh --help)" ;;
esac

say "${c_b}S21 (o1s) Linux setup${c_0}  -  repo: $ROOT"
check_and_fix_pc
ask_questions
host_check
get_stock_files
do_build
summary
