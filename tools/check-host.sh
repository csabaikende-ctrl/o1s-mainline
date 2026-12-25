#!/bin/bash
# check-host.sh - check that this PC (Linux or WSL2) has what the o1s tools
# need, before building or starting a tethered boot. Changes nothing, except
# loading kernel modules and adding/removing a throwaway nftables table when
# run as root.
#
# Usage: tools/check-host.sh            (as root for the full tether checks)
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
FAILS=0; WARNS=0
ok()   { printf '  \033[32mok\033[0m    %s\n' "$*"; }
warn() { printf '  \033[33mwarn\033[0m  %s\n' "$*"; WARNS=$((WARNS+1)); }
bad()  { printf '  \033[31mFAIL\033[0m  %s\n' "$*"; FAILS=$((FAILS+1)); }
have() { command -v "$1" >/dev/null 2>&1; }
need() { # need <command> <package> <what for>
  if have "$1"; then ok "$1"; else bad "$1 missing (pacman -S $2) - needed for $3"; fi
}

ISROOT=0; [ "$(id -u)" = 0 ] && ISROOT=1
WSL=0; grep -qi microsoft /proc/version 2>/dev/null && WSL=1

echo "== host"
[ $WSL = 1 ] && ok "WSL2 detected ($(uname -r))" || ok "Linux $(uname -r)"
if [ $ISROOT = 1 ]; then ok "running as root"
else warn "not root: tether and image checks are partial (run as root for all)"; fi
have sudo || [ $ISROOT = 1 ] || warn "no sudo and not root: root-only tools can't run"
case "$ROOT" in
  /mnt/[a-z]/*) warn "repo is on a Windows drive ($ROOT): builds are slow and file modes break; move it into the WSL home";;
esac
FREE=$(df -Pk "$ROOT" | awk 'NR==2{print int($4/1048576)}')
if [ "${FREE:-0}" -ge 40 ]; then ok "${FREE} GB free"; else warn "only ${FREE} GB free (a kernel build plus images wants ~40 GB)"; fi

echo "== build tools"
need git git "cloning"
need clang clang "the kernel build (KERNEL_LLVM=1)"
need ld.lld lld "the kernel build"
need "${CROSS_USER:-aarch64-linux-gnu-}gcc" aarch64-linux-gnu-gcc "build.sh (initramfs /init; or set CROSS_USER=...)"
need dtc dtc "device tree"
need bc bc "the kernel build"
need cpio cpio "the initramfs"
need python3 python "build scripts"
need rustc rust "the kernel's Rust Binder (Droidloom)"
need bindgen rust-bindgen "the kernel's Rust Binder (Droidloom)"
if have rustc; then
  if [ -d "$(rustc --print sysroot 2>/dev/null)/lib/rustlib/src/rust/library" ]; then ok "rust-src"
  else bad "rust-src missing (pacman -S rust-src) - needed for the kernel's Rust Binder"; fi
fi
need bsdtar libarchive "the root image build"
need mkfs.ext4 e2fsprogs "the root image build"
need arch-chroot arch-install-scripts "the root image build"
if [ -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ]; then ok "ARM64 binfmt (qemu-aarch64) registered"
else warn "ARM64 binfmt not registered (pacman -S qemu-user-static-binfmt, then restart systemd-binfmt) - needed only for build-rootfs.sh"; fi

echo "== tethered boot"
need qemu-nbd qemu-img "serving the root disk"
need nft nftables "sharing internet with the phone"
need ip iproute2 "the phone's USB network"
need ssh openssh "reaching the phone"
if [ $ISROOT = 1 ]; then
  for m in cdc_ncm cdc_ether nbd; do
    if modprobe "$m" 2>/dev/null || [ -d "/sys/module/$m" ]; then ok "kernel module $m"
    else bad "kernel module $m not available - the phone's USB network or the overlay sync will not work"; fi
  done
  if nft -f - 2>/dev/null <<'EOF'
table ip o1s_check {
  chain post { type nat hook postrouting priority srcnat; ip saddr 10.21.0.0/24 masquerade; }
}
EOF
  then nft delete table ip o1s_check 2>/dev/null; ok "nftables NAT (masquerade)"
  else bad "nftables NAT does not work - the phone gets no internet (the root disk still works)"; fi
else
  for m in cdc_ncm cdc_ether nbd; do
    if [ -d "/sys/module/$m" ] || modinfo "$m" >/dev/null 2>&1; then ok "kernel module $m"
    else warn "kernel module $m not found (re-run as root to try loading it)"; fi
  done
fi
if ip route show default 2>/dev/null | grep -q .; then ok "default route via $(ip route show default | awk '{print $5; exit}')"
else warn "no default route: the phone will have no internet"; fi
if [ $WSL = 1 ]; then
  if [ -d /sys/module/vhci_hcd ] || { [ $ISROOT = 1 ] && modprobe vhci_hcd 2>/dev/null; }; then
    ok "USB/IP (vhci_hcd) present: usbipd-win can attach the phone"
  else
    warn "USB/IP (vhci_hcd) not loaded yet: it loads when usbipd-win first attaches a device"
  fi
fi
if have ufw && [ $ISROOT = 1 ] && ufw status 2>/dev/null | grep -q '^Status: active'; then
  ok "ufw active: tether-root.sh adds and removes its own rules"
fi
PHONE=""
for n in /sys/class/net/*; do
  d=$(basename "$(readlink -f "$n/device/driver" 2>/dev/null)" 2>/dev/null || true)
  case "$d" in cdc_ncm|cdc_ether|rndis_host) PHONE=${n##*/};; esac
done
[ -n "$PHONE" ] && ok "phone USB network is up right now: $PHONE" ||
  echo "  info  phone USB network not visible (normal unless the phone is booted into Linux and attached)"

echo "== images"
for f in artifacts/rootfs-o1s.img artifacts/odin/o1s-recovery-tethered.tar.md5; do
  if [ -f "$ROOT/$f" ]; then ok "$f"; else warn "$f not built yet"; fi
done
[ -f "$ROOT/artifacts/tether-overlay.qcow2" ] && ok "tether overlay exists (the phone's changes are kept)" ||
  echo "  info  no tether overlay yet (tether-root.sh creates one on first run)"

echo
if [ $FAILS = 0 ]; then echo "== done: $WARNS warning(s), nothing blocking"
else echo "== done: $FAILS problem(s), $WARNS warning(s)"; fi
[ $FAILS = 0 ]
