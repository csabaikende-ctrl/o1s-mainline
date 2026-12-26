# Using the tools from Windows (WSL2)

> 🇧🇷 [Português](pt-BR/WSL.md)

The build and tether scripts in `tools/` are Linux bash scripts. On Windows
they run inside WSL2 (Windows Subsystem for Linux), which is a real Linux
kernel in a light VM.

> **Status:** tested by selekt.wrx (2026-12): the build works and the phone boots
> tethered, but the usbipd USB link kept dropping and freezing the phone.
> These steps come from what the scripts need and
> from Microsoft's WSL2 kernel config (`linux-msft-wsl-6.18.y`), which has
> `cdc_ncm`, `cdc_ether`, `nbd`, USB/IP and nftables built as modules. Please
> report what worked and what didn't.

## What needs what

| Task | Needs | On Windows |
| --- | --- | --- |
| Flash a recovery image | Brokkr | Windows build of Brokkr, no WSL needed |
| Native install (Linux on the phone itself) | the S21 Linux Helper app | Nothing on the PC after flashing |
| Tethered boot (root disk served by the PC) | `tools/tether-root.sh` | WSL2 + usbipd-win |
| Building the kernel, recovery and root images | `tools/build*.sh` | WSL2 |
| Phone scripts over SSH (`test-vibrator.sh`, `install-*.sh`…) | ssh, scp | WSL2 (or Git Bash) |

The simplest Windows setup is: flash the native recovery with Brokkr, then
install Linux with the helper app. Then the phone boots Linux on its own and
no PC is needed after that.

## 1. Flashing with Brokkr (no WSL)

1. Install Samsung's USB driver for Windows. Brokkr uses the same VCOM driver
   as Odin.
2. Get Brokkr only from the official releases:
   https://github.com/Gabriel2392/brokkr-flash/releases (for example
   `Brokkr-<version>-windows-x64.exe`).
3. Put the phone in download mode (power off, then hold Volume Up + Volume Down
   and plug in USB).
4. Put the `.tar.md5` in the **AP** slot only. Leave BL, CP and CSC empty.
5. Flash. Only the RECOVERY partition gets written.

Never flash anything into `sboot`, `pit`, `modem`, `efs`, `sec_efs` or `cpefs`.

## 2. Setting up WSL2

In PowerShell as administrator:

```powershell
wsl --install archlinux
```

Ubuntu also works (`wsl --install Ubuntu`), but the scripts are written for
Arch package names. Every script says which package it is missing.

Inside WSL, make sure systemd is on (the Arch image enables it by default).
`/etc/wsl.conf` should contain:

```ini
[boot]
systemd=true
```

Then in PowerShell run `wsl --shutdown` and open WSL again.

**First start: make a normal user.** The Arch image logs you in as `root` and
has no `sudo` installed, so every `sudo ...` command in this guide fails with
`sudo: command not found`. Run this once as root (pick your own user name;
`passwd` asks for a new password):

```bash
pacman -Syu --needed sudo
useradd -m -G wheel youruser
passwd youruser
echo '%wheel ALL=(ALL:ALL) ALL' > /etc/sudoers.d/wheel
printf '\n[user]\ndefault=youruser\n' >> /etc/wsl.conf
```

Then run `wsl --terminate archlinux` in PowerShell and open WSL again: you are
now that user, and `sudo` works. (If you'd rather stay root, leave `sudo` off
the commands below; they work the same.)

If `pacman` complains about keys or signatures, run
`pacman-key --init && pacman-key --populate archlinux` as root first.

**Keep the project inside WSL's own disk** (for example `~/o1s-mainline`), not
under `/mnt/c/...`. Builds on Windows drives are many times slower, and file
modes and symlinks break there.

> **Shortcut:** `tools/setup.sh` inside WSL (or `tools\windows\setup.ps1` from
> Windows) does sections 2 and 3 for you: packages, pacman keys, systemd, your
> stock images, the build. See the README's "One-command setup".

## 3. Building (WSL)

Install the build tools (Arch):

```bash
sudo pacman -Syu --needed base-devel git clang lld llvm aarch64-linux-gnu-gcc \
  dtc python bc cpio libarchive qemu-img qemu-user-static \
  qemu-user-static-binfmt e2fsprogs arch-install-scripts rust rust-src rust-bindgen
```

Check the setup with `tools/check-host.sh` (run it as root for the full
tethered-boot checks; it changes nothing permanent). Then follow the README's **Building** section inside WSL: clone the repo into
your WSL home, clone Linux v7.4 into `linux/`, apply the patches, and run:

```bash
KERNEL_LLVM=1 STOCK=/path/to/your/boot.img tools/build.sh
```

```bash
tools/build-recovery.sh
```

- `tools/build-recovery.sh` needs `reference/recovery-lineage.img` (or `BASE=path`), your
  phone's own recovery partition. Pull it in Android with `adb` (adb for
  Windows can save it under `C:\`, then copy it into WSL).
- `tools/build-rootfs.sh` builds an ARM64 root image in a chroot. That needs
  `qemu-user-static` with binfmt support, and loop devices. Both work in WSL2
  with systemd on. It's slow because every ARM64 program runs emulated.
- The finished `.tar.md5` files are in `artifacts/odin/`. Open them from
  Windows at `\\wsl$\archlinux\home\<you>\o1s-mainline\artifacts\odin\` and
  flash them with Brokkr.

## 4. Tethered boot (WSL + usbipd-win)

In a tethered boot the phone's Linux root disk stays on the PC and goes over
USB. WSL can't see USB devices on its own, so the phone has to be passed to it
with usbipd-win.

1. Install usbipd-win in Windows (PowerShell):

   ```powershell
   winget install usbipd
   ```

   Then **close PowerShell and open a new one**: a window that was already open
   doesn't see the new `usbipd` command ("not recognized"). If it still isn't
   found, call it by its full path:
   `& "C:\Program Files\usbipd-win\usbipd.exe" list`

2. In WSL, install the tether tools:

   ```bash
   sudo pacman -S --needed qemu-img nftables iproute2 usbutils
   ```

3. Boot the phone into Linux (Volume Up + Power with USB plugged in). Wait
   until a new USB network device shows up in Windows.
4. In PowerShell as administrator, find the phone and pass it to WSL:

   ```powershell
   usbipd list
   usbipd bind --busid <busid>
   usbipd attach --wsl --busid <busid> --auto-attach
   ```

   `--auto-attach` hands the phone to WSL again whenever it reconnects. `bind`
   only has to be done once per USB port.
5. In WSL, check that the network device is there:

   ```bash
   sudo modprobe cdc_ncm cdc_ether; ip -br link
   ```

6. Start the tether as usual:

   ```bash
   sudo tools/tether-root.sh
   ```

7. Once the phone has booted, `ssh user@10.21.0.2` works from WSL.

Shut the phone down before stopping `tether-root.sh` with Ctrl-C, same as on
Linux.

### If it doesn't work

- **No network device in WSL:** check `lsusb` in WSL. If the phone is listed
  but there's no interface, the WSL kernel is missing the driver. Run
  `wsl --update` in PowerShell and try again.
- **Phone keeps waiting for the root disk:** Windows Defender Firewall doesn't
  see WSL-internal traffic, but a VPN client on Windows can capture the
  `10.21.0.0/24` range. Turn the VPN off for the test.
- **`usbipd attach` fails:** close Brokkr and anything else using the phone,
  then try again.

## 5. Phone scripts over SSH

The `tools/*` scripts that only talk to the phone (`test-vibrator.sh`,
`install-sensorhub.sh`, `phone-run.sh` and so on) use `ssh` and `scp`. They
work in WSL once the phone is reachable at `10.21.0.2`, which means the
tethered setup above. They also work from Git Bash if the phone's USB network
is reachable from Windows.

They log in with the key `~/.ssh/o1s_phone`. Make it once, in a second WSL
terminal while `tether-root.sh` keeps running in the first:

```bash
ssh-keygen -t ed25519 -f ~/.ssh/o1s_phone -N ""
```
```bash
ssh-copy-id -i ~/.ssh/o1s_phone.pub user@10.21.0.2
```

`ssh-copy-id` asks for the phone user's password (the PIN you gave
`build-rootfs.sh`). After that, run a script from the repo folder, for example:

```bash
tools/haptics/test-vibrator.sh
```

Scripts that use `sudo` on the phone ask for the same PIN once.

### Add-ons on the phone instead of the PC

`add-denial.sh` and `add-droidloom.sh` normally change the image on the PC
through ARM emulation, which is slow, and they refuse once a tethered overlay
exists. With the phone booted, run them on the phone instead. That's native
ARM, so it's much faster, and the overlay stays:

```bash
tools/addon-on-phone.sh denial
```
```bash
tools/addon-on-phone.sh droidloom
```

The phone needs internet, which `tether-root.sh` shares from the PC. Each one
asks for the phone's PIN once (for `sudo`). Reboot the phone afterwards.
Droidloom needs about 5 GiB free on the phone's root disk and stops with a
message if there's less.
