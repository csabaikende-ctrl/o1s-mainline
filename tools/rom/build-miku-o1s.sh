#!/bin/bash
# build-miku-o1s.sh - build Miku-Picked UI for the Galaxy S21 (o1s) on a
# build server, with the S21 Linux Helper, optionally Google apps and
# optionally without metadata encryption (for Linux installed on /data).
#
# Run on the build server (x86_64 Linux, 500+ GB disk, 32+ GB RAM):
#   tools/rom/build-miku-o1s.sh [setup|sync|build|all]     (default: all)
#
# Settings (environment):
#   ROM_DIR=~/miku          where the source tree lives
#   GAPPS=true|false        Google apps (MindTheGapps)          [true]
#   METADATA_ENC=true|false whole-disk metadata encryption      [false]
#                           false = Linux on /data can mount it; switching
#                           between the two needs a data format on the phone
#   VARIANT=userdebug|user  build variant                       [userdebug]
#   RELEASE=bp4a            release config                      [bp4a]
#   KEYS_DIR=path           your signing keys in lineage-priv-template layout
#                           (keys.mk plus the .pk8/.x509.pem files); copied
#                           to vendor/lineage-priv/keys. Default: use what is
#                           already in vendor/lineage-priv/keys.
#   ALLOW_TEST_KEYS=1       build with the public AOSP test keys (not for
#                           daily use: anyone can sign updates for those)
#   JOBS=N                  parallel jobs                       [nproc]
#
# The device and common trees come from csabaikende-ctrl's forks (branch
# picked-16): they carry the Linux Helper and the metadata-encryption switch.
# Everything else is Miku-Picked UI's own manifest. Nothing here prints or
# copies the signing keys anywhere except vendor/lineage-priv/keys.
set -euo pipefail
ROM_DIR=${ROM_DIR:-$HOME/miku}
GAPPS=${GAPPS:-true}
METADATA_ENC=${METADATA_ENC:-false}
VARIANT=${VARIANT:-userdebug}
RELEASE=${RELEASE:-bp4a}
JOBS=${JOBS:-$(nproc)}
# Shared servers: do not take more than half of the cores by default.
[ -n "${JOBS_SET:-}" ] || { [ "$JOBS" -gt 48 ] && JOBS=48; }
MANIFEST=https://github.com/Miku-Picked-UI/manifesto
BRANCH=picked-16
MINE=https://github.com/csabaikende-ctrl
LOG_DIR=$ROM_DIR/build-logs

say()  { printf '\n== %s\n' "$*"; }
fail() { printf '\nbuild-miku-o1s: %s\n' "$*" >&2; exit 1; }

step_setup() {
  say "build host"
  [ "$(uname -m)" = x86_64 ] || fail "needs an x86_64 host"
  local free; free=$(df -Pk "$(dirname "$ROM_DIR")" | awk 'NR==2{print int($4/1048576)}')
  [ "$free" -ge 400 ] || echo "WARNING: only $free GB free; a synced tree plus one build needs about 400 GB"
  local mem; mem=$(awk '/MemTotal/{print int($2/1048576)}' /proc/meminfo)
  [ "$mem" -ge 30 ] || echo "WARNING: $mem GB RAM; 32 GB or more is recommended (add swap if the build gets killed)"
  echo "$(nproc) cores, ${mem} GB RAM, ${free} GB free"
  local need=(repo git git-lfs python3 ccache bc bison flex gperf zip unzip curl rsync xsltproc lz4 java openssl make gcc g++)
  local missing=() c
  for c in "${need[@]}"; do command -v "$c" >/dev/null || missing+=("$c"); done
  if [ ${#missing[@]} -eq 0 ]; then
    echo "build tools: all there"
  elif ! sudo -n true 2>/dev/null && [ "${ASK_SUDO:-0}" != 1 ]; then
    fail "missing: ${missing[*]} and no passwordless sudo. Ask the server admin, or rerun with ASK_SUDO=1"
  elif command -v apt-get >/dev/null; then
    sudo apt-get update -q
    sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -q bc bison build-essential ccache curl \
      flex g++-multilib gcc-multilib git git-lfs gnupg gperf imagemagick lib32readline-dev \
      lib32z1-dev libelf-dev liblz4-tool libsdl1.2-dev libssl-dev libxml2 libxml2-utils lzop \
      pngcrush rsync schedtool squashfs-tools xsltproc zip zlib1g-dev python3 python-is-python3 repo
  elif command -v pacman >/dev/null; then
    sudo pacman -S --needed --noconfirm base-devel bc ccache curl git git-lfs gnupg gperf \
      imagemagick lz4 lzop libxml2 libxslt pngcrush rsync squashfs-tools zip python repo
  else
    fail "unknown distribution: install the LineageOS build packages and repo by hand"
  fi
  git lfs install --skip-repo >/dev/null 2>&1 || true
  git config --global user.name >/dev/null || git config --global user.name "o1s builder"
  git config --global user.email >/dev/null || git config --global user.email "o1s-builder@localhost"
  git config --global color.ui false
}

# repo tool: the server's own by default. OFFICIAL_REPO=1 uses Google's
# launcher and git-repo instead (installed to ~/.local/bin).
if [ "${OFFICIAL_REPO:-0}" = 1 ]; then
  export REPO_URL=${REPO_URL:-https://gerrit.googlesource.com/git-repo}
  export REPO_REV=${REPO_REV:-stable}
  if [ ! -x "$HOME/.local/bin/repo" ]; then
    mkdir -p "$HOME/.local/bin"
    curl -fsSL https://storage.googleapis.com/git-repo-downloads/repo -o "$HOME/.local/bin/repo.new" \
      && chmod +x "$HOME/.local/bin/repo.new" && mv "$HOME/.local/bin/repo.new" "$HOME/.local/bin/repo"
  fi
  export PATH=$HOME/.local/bin:$PATH
fi

# Android's build opens many files at once.
ulimit -n "$(ulimit -Hn)" 2>/dev/null || true

step_sync() {
  say "source: $MANIFEST ($BRANCH) + o1s forks"
  mkdir -p "$ROM_DIR" && cd "$ROM_DIR"
  [ -d .repo ] || repo init -u "$MANIFEST" -b "$BRANCH" --git-lfs --depth=1
  mkdir -p .repo/local_manifests
  cp .repo/manifests/local_manifests/o1s.xml .repo/local_manifests/o1s.xml
  # Swap the device and common trees for the forks that carry the helper
  # and the encryption switch.
  cat > .repo/local_manifests/zz-o1s-forks.xml <<XML
<?xml version="1.0" encoding="UTF-8"?>
<manifest>
  <remote name="o1s-mine" fetch="$MINE" />
  <remove-project name="android_device_samsung_o1s" />
  <remove-project name="android_device_samsung_universal2100-common" />
  <project path="device/samsung/o1s" name="android_device_samsung_o1s" remote="o1s-mine" revision="$BRANCH" />
  <project path="device/samsung/universal2100-common" name="android_device_samsung_universal2100-common" remote="o1s-mine" revision="$BRANCH" />
</manifest>
XML
  repo sync -c -j"$JOBS" --force-sync --no-clone-bundle --no-tags --optimized-fetch --prune
  grep -q S21LinuxHelper device/samsung/o1s/device.mk || fail "device tree has no S21 Linux Helper (wrong branch?)"
  grep -q EXYNOS2100_METADATA_ENCRYPTION device/samsung/universal2100-common/common.mk \
    || fail "common tree has no metadata-encryption switch (wrong branch?)"
  echo "device: $(git -C device/samsung/o1s log --oneline -1)"
  echo "common: $(git -C device/samsung/universal2100-common log --oneline -1)"
}

step_keys() {
  cd "$ROM_DIR"
  local K=vendor/lineage-priv/keys
  if [ -n "${KEYS_DIR:-}" ]; then
    [ -f "$KEYS_DIR/keys.mk" ] || fail "KEYS_DIR=$KEYS_DIR has no keys.mk (lineage-priv-template layout expected)"
    mkdir -p "$K" && chmod 700 vendor/lineage-priv "$K"
    cp -a "$KEYS_DIR"/. "$K"/
  fi
  if [ -f "$K/keys.mk" ]; then
    local n; n=$(ls "$K"/*.pk8 2>/dev/null | wc -l)
    [ "$n" -gt 0 ] || fail "$K/keys.mk is there but no .pk8 keys"
    chmod -R go-rwx vendor/lineage-priv
    echo "signing with your keys ($n keys in $K)"
  elif [ "${ALLOW_TEST_KEYS:-0}" = 1 ]; then
    echo "WARNING: signing with the public AOSP test keys (ALLOW_TEST_KEYS=1)"
  else
    fail "no signing keys in $K. Set KEYS_DIR=<your keys> or ALLOW_TEST_KEYS=1"
  fi
}

step_build() {
  step_keys
  cd "$ROM_DIR"
  mkdir -p "$LOG_DIR"
  local log; log=$LOG_DIR/build-$(date +%Y%m%d-%H%M).log
  say "build: lineage_o1s-$RELEASE-$VARIANT, GAPPS=$GAPPS, metadata encryption=$METADATA_ENC"
  echo "log: $log"
  export MIKU_GAPPS=$GAPPS
  export EXYNOS2100_METADATA_ENCRYPTION=$METADATA_ENC
  export USE_CCACHE=1 CCACHE_EXEC=$(command -v ccache || true)
  [ -n "$CCACHE_EXEC" ] && ccache -M 50G >/dev/null
  set +u
  # shellcheck disable=SC1091
  source build/envsetup.sh
  lunch "lineage_o1s-$RELEASE-$VARIANT"
  set -u
  m -j"$JOBS" bacon 2>&1 | tee "$log"
  [ "${PIPESTATUS[0]}" = 0 ] || fail "build failed, see $log"
  say "output"
  ls -lh "$OUT"/*.zip "$OUT"/recovery.img "$OUT"/boot.img 2>/dev/null || true
  (cd "$OUT" && sha256sum ./*.zip 2>/dev/null) || true
}

case "${1:-all}" in
  setup) step_setup ;;
  sync)  step_sync ;;
  build) step_build ;;
  all)   step_setup; step_sync; step_build ;;
  *) fail "usage: $0 [setup|sync|build|all]" ;;
esac
