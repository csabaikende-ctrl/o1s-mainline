#!/bin/bash
# Runs ON THE PHONE as the normal user (install-steam.sh copies it over).
# Installs Valve's native ARM64 Steam client the way the Steam Frame runs it:
#   1. packages from Arch Linux ARM (sudo)
#   2. gtk2, built from GNOME's tarball with Arch's recipe (sudo to install)
#   3. Steam bootstrap from Valve's update server, SHA-256 checked against
#      Valve's manifest; Steam updates itself from there on first start
#   4. FEX's x86-64 Ubuntu 24.04 RootFS for x86 games (hash checked);
#      Steam downloads the FEX emulator itself
#   5. app-grid entries
# Re-running skips finished steps. STEAM_FEX=0 skips step 4.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
STEAMROOT=$HOME/.local/share/Steam
CHANNEL=steam_client_linuxarm64
CDN=https://client-update.steamstatic.com
FEXLIST=https://rootfs.fex-emu.gg/RootFS_links.json
STEAM_FEX=${STEAM_FEX:-1}
step() { printf '\n== %s\n' "$*"; }
fail() { echo "steam setup: $*" >&2; exit 1; }

[ "$(id -u)" != 0 ] || fail "run as the normal user, not root"
grep -qw atomics /proc/cpuinfo || fail "CPU lacks Armv8.1 atomics; the native Steam client needs them"
[ "$(getconf PAGESIZE)" = 4096 ] || fail "4K pages needed (FEX)"

step "1/5 Packages"
# x86 Steam guides say to enable [multilib]; Arch Linux ARM has no such repo
# and pacman then refuses every install. Say so instead of failing vaguely.
if grep -q '^\[multilib\]' /etc/pacman.conf && [ ! -e /var/lib/pacman/sync/multilib.db ]; then
  fail "/etc/pacman.conf enables [multilib], which Arch Linux ARM does not have (x86-only).
Comment it out, then run this again:
  sudo sed -i '/^\[multilib\]/,/^Include/ s/^/#/' /etc/pacman.conf"
fi
# -Syu, not -S: with package lists older than the mirror, -S asks for files
# the mirror has already replaced (404) and installs nothing. Arch only
# supports refreshing and upgrading together.
sudo pacman -Syu --needed --noconfirm base-devel unzip python lsof openal libibus libvpx \
  squashfs-tools libvdpau sdl3 sdl3_image sdl3_ttf libayatana-appindicator \
  xxhash glib2-devel gobject-introspection curl ca-certificates

step "2/5 gtk2 (needed by Steam's login window)"
if pacman -Q gtk2 >/dev/null 2>&1; then
  echo "already installed: $(pacman -Q gtk2)"
else
  B=$(mktemp -d /tmp/o1s-gtk2.XXXXXX)
  cp "$HERE"/gtk2/* "$B/"
  (cd "$B" && MAKEFLAGS="-j$(nproc)" makepkg -si --noconfirm --skippgpcheck) || fail "gtk2 build failed (files kept in $B)"
  rm -rf "$B"
fi

step "3/5 Steam client from Valve ($CHANNEL)"
if [ -x "$STEAMROOT/steamrtarm64/steam" ]; then
  echo "already installed in $STEAMROOT (Steam keeps itself up to date)"
else
  T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
  curl -fsSL "$CDN/$CHANNEL" -o "$T/manifest.vdf"
  read -r FILE SHA < <(python3 -I - "$T/manifest.vdf" <<'PY'
import re, sys
text = open(sys.argv[1]).read()
m = re.search(r'"bins_linuxarm64_linuxarm64"\s*\{(.*?)\}', text, re.S)
if not m:
    sys.exit("bins_linuxarm64_linuxarm64 not in Valve's manifest")
body = m.group(1)
f = re.search(r'"file"\s+"([^"]+)"', body).group(1)
s = re.search(r'"sha2"\s+"([0-9a-f]{64})"', body).group(1)
if not re.fullmatch(r'[A-Za-z0-9_.]+', f):
    sys.exit("unexpected file name in manifest")
print(f, s)
PY
)
  echo "downloading $FILE"
  curl -fL --progress-bar "$CDN/$FILE" -o "$T/bins.zip"
  echo "$SHA  $T/bins.zip" | sha256sum -c --quiet - || fail "checksum mismatch: download is not what Valve's manifest says"
  echo "checksum OK (matches Valve's manifest)"
  mkdir -p "$STEAMROOT/package"
  # Some entries use Windows separators (steamrtarm64\libs\...): unpack with
  # Python so they become real folders, and never outside $STEAMROOT.
  python3 -I - "$T/bins.zip" "$STEAMROOT" <<'PY'
import os, stat, sys, zipfile
src, dst = sys.argv[1], os.path.realpath(sys.argv[2])
with zipfile.ZipFile(src) as z:
    for info in z.infolist():
        name = info.filename.replace("\\", "/")
        path = os.path.normpath(os.path.join(dst, name))
        if not path.startswith(dst + os.sep):
            sys.exit("unsafe path in zip: " + name)
        if name.endswith("/"):
            os.makedirs(path, exist_ok=True)
            continue
        os.makedirs(os.path.dirname(path), exist_ok=True)
        attr = info.external_attr >> 16
        if stat.S_ISLNK(attr):
            # Library aliases (libcurl.so -> libcurl.so.4.8.0): same folder only.
            target = z.read(info).decode()
            if "/" in target or "\\" in target or target in ("", ".", ".."):
                sys.exit("unsafe symlink in zip: %s -> %s" % (name, target))
            if os.path.lexists(path):
                os.remove(path)
            os.symlink(target, path)
            continue
        if os.path.islink(path):
            os.remove(path)
        with z.open(info) as fi, open(path, "wb") as fo:
            fo.write(fi.read())
        # Valve's zip marks most files 0666: never group/world-writable here.
        os.chmod(path, (attr & 0o755) or 0o644)
PY
  rm -rf "$T"; trap - EXIT
fi
chmod -R u+rwX "$STEAMROOT/steamrtarm64"
for f in steam steamwebhelper steamwebhelper.sh gldriverquery vulkandriverquery steamsysinfo; do
  [ -e "$STEAMROOT/steamrtarm64/$f" ] && chmod +x "$STEAMROOT/steamrtarm64/$f"
done
[ -e "$STEAMROOT/steam.sh" ] && chmod +x "$STEAMROOT/steam.sh"
ln -sfn "$STEAMROOT/steamrtarm64" "$STEAMROOT/steamrt64"
touch "$STEAMROOT/.steam-enable-steamrt64-client"
mkdir -p "$HOME/.steam"
ln -sfn "$STEAMROOT" "$HOME/.steam/steam"
ln -sfn "$STEAMROOT" "$HOME/.steam/root"
ln -sfn "$STEAMROOT/linuxarm64" "$HOME/.steam/sdkarm64"
ln -sfn "$STEAMROOT/linux64" "$HOME/.steam/sdk64"
ln -sfn "$STEAMROOT/linux32" "$HOME/.steam/sdk32"
# The client asks for libvpx.so.6 and libappindicator.so.1, which the
# bootstrap does not ship: point them at the system's newer libraries, inside
# Steam's own folder only, and never over a copy Valve might ship later.
if [ ! -e "$STEAMROOT/steamrtarm64/libvpx.so.6" ]; then
  VPX=$(ls /usr/lib/libvpx.so.[0-9]* 2>/dev/null | grep -E '\.so\.[0-9]+$' | sort -V | tail -n 1 || true)
  [ -n "$VPX" ] && ln -s "$VPX" "$STEAMROOT/steamrtarm64/libvpx.so.6"
fi
if [ ! -e "$STEAMROOT/steamrtarm64/libappindicator.so.1" ] && [ -e /usr/lib/libayatana-appindicator3.so.1 ]; then
  ln -s /usr/lib/libayatana-appindicator3.so.1 "$STEAMROOT/steamrtarm64/libappindicator.so.1"
fi

step "4/5 x86-64 RootFS for FEX (x86 games)"
R=$HOME/.fex-emu/RootFS/Ubuntu_24_04
if [ "$STEAM_FEX" != 1 ]; then
  echo "skipped (STEAM_FEX=0): only native ARM64 games will run"
elif [ -d "$R/usr" ]; then
  echo "already unpacked in $R"
else
  mkdir -p "$HOME/.cache"
  T=$(mktemp -d "$HOME/.cache/o1s-fexroot.XXXXXX")
  read -r URL HASH < <(curl -fsSL "$FEXLIST" | python3 -I -c '
import json, sys
d = json.load(sys.stdin)["v1"]
e = d["Ubuntu 24.04 (SquashFS)"]
print(e["URL"], e["Hash"])')
  case "$URL" in https://rootfs.fex-emu.gg/*) ;; *) fail "unexpected RootFS URL";; esac
  echo "downloading $URL (about 1-2 GB)"
  curl -fL --progress-bar "$URL" -o "$T/rootfs.sqsh"
  GOT3=$(xxhsum -H3 "$T/rootfs.sqsh" | awk '{print $1}' | sed 's/^XXH3_//')
  GOT64=$(xxhsum -H64 "$T/rootfs.sqsh" | awk '{print $1}')
  if [ "$GOT3" != "$HASH" ] && [ "$GOT64" != "$HASH" ]; then
    rm -rf "$T"; fail "RootFS hash mismatch (FEX lists $HASH)"
  fi
  echo "hash OK (matches FEX's list)"
  mkdir -p "$(dirname "$R")"
  unsquashfs -q -d "$R" "$T/rootfs.sqsh"
  rm -rf "$T"
fi
if [ "$STEAM_FEX" = 1 ]; then
  sudo mkdir -p /usr/share/guestos
  sudo ln -sfn "$R" /usr/share/guestos/fex-mesa
  mkdir -p "$HOME/.fex-emu"
  [ -f "$HOME/.fex-emu/Config.json" ] || printf '{\n  "Config": {\n    "RootFS": "Ubuntu_24_04"\n  }\n}\n' > "$HOME/.fex-emu/Config.json"
  # Opt-in per game (launch options: o1s-fex-vk %command%): x86 Vulkan
  # through FEX's thunks to PanVK instead of the RootFS's x86 Mesa.
  sudo install -m755 "$(dirname "$0")/o1s-fex-vk" /usr/local/bin/o1s-fex-vk
  echo "Vulkan thunks: /usr/local/bin/o1s-fex-vk (o1s-fex-vk --check)"
fi

step "5/5 App grid"
A=$HOME/.local/share/applications
mkdir -p "$A"
# Launcher that sets the Vulkan/DXVK environment for every game Steam starts.
# Steam has no global launch options; games inherit Steam's environment, and a
# game's own launch options still override any of these values.
mkdir -p "$HOME/.local/bin"
cat > "$HOME/.local/bin/o1s-steam" <<'EOF'
#!/bin/sh
# Generated by tools/steam/phone-steam-setup.sh
STEAMRT="$HOME/.local/share/Steam/steamrtarm64"
PANVK_ICD=/opt/panvk-v9/share/vulkan/icd.d/panfrost_icd.aarch64.json
if [ -f "$PANVK_ICD" ]; then
  export VK_DRIVER_FILES="${VK_DRIVER_FILES:-$PANVK_ICD}"
  export PAN_I_WANT_A_BROKEN_VULKAN_DRIVER="${PAN_I_WANT_A_BROKEN_VULKAN_DRIVER:-1}"
  # Vulkan heap size PanVK reports; DXVK budgets against it.
  export PANVK_HEAP_MB="${PANVK_HEAP_MB:-3584}"
  # DXVK's pipeline-library path builds shaders PanVK cannot compile yet.
  export DXVK_CONFIG="${DXVK_CONFIG:-dxvk.enableGraphicsPipelineLibrary=False}"
fi
# MangoHud overlay (fps, CPU, RAM) when its Vulkan layer is installed.
for l in "$HOME/.local/share/vulkan/implicit_layer.d" /usr/share/vulkan/implicit_layer.d; do
  if [ -f "$l/MangoHud.aarch64.json" ] || [ -f "$l/MangoHud.x86_64.json" ]; then
    export MANGOHUD="${MANGOHUD:-1}"; break
  fi
done
export LD_LIBRARY_PATH="$STEAMRT${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
exec "$STEAMRT/steam" "$@"
EOF
chmod 755 "$HOME/.local/bin/o1s-steam"
RUN="$HOME/.local/bin/o1s-steam"
ICON=steam
[ -n "$(find "$STEAMROOT" -maxdepth 3 -name 'steam*.png' -print -quit 2>/dev/null)" ] || ICON=applications-games
cat > "$A/steam-arm64.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Steam
Comment=Steam in Big Picture mode (touch and controllers)
Exec=$RUN -gamepadui
Icon=$ICON
Terminal=false
Categories=Game;
StartupWMClass=steam
EOF
cat > "$A/steam-arm64-desktop.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Steam (desktop mode)
Comment=Steam's normal window (small on a phone screen)
Exec=$RUN
Icon=$ICON
Terminal=false
Categories=Game;
StartupWMClass=steam
EOF
echo
echo "Done. Open \"Steam\" from the app grid. The first start downloads the rest"
echo "of the client from Valve (several minutes) and then asks you to log in."
