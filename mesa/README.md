# Mesa patch

> 🇧🇷 [Português](README.pt-BR.md)

`patch_mesa_g78.py` adds the Samsung Exynos 2100 Mali-G78 (GPU_PROD_ID
0x9202, PAN_PROD_ID(9,2,2)) to Mesa's Panfrost model table
(`src/panfrost/model/pan_model.c`). Developed against Mesa 26.2.4 and used with
Mesa 26.3.2.

## How the port uses it

`tools/add-mesa-g78.sh` builds a patched Mesa 26.3.2 inside the root image and
installs it to `/opt/mesa-g78`:

- Gallium drivers `panfrost,llvmpipe`, platforms `x11,wayland`, `-Dglx=dri`.
  X11 support matters: a Wayland-only build sent XWayland apps (Steam, many
  games) to software rendering.
- `/etc/environment.d/30-mesa-g78.conf` points apps at it.
- On a phone that already has the old Wayland-only build, run
  `tools/mesa-g78-x11.sh` to rebuild it with X11 support.

Vulkan (PanVK for Bifrost v9) is built separately by
`tools/build-panvk-v9.sh` and used per app with `panvk-run <app>`.

## Using the patch by hand

From the root of your Mesa checkout:

```sh
python3 /path/to/o1s-mainline/mesa/patch_mesa_g78.py
# then build Mesa for arm64 (Panfrost) as usual, e.g.:
# meson setup build -Dplatforms=x11,wayland -Dglx=dri -Dgallium-drivers=panfrost,llvmpipe
# ninja -C build
```

The script backs up `pan_model.c` to `pan_model.c.pre-g78`, refuses to run
twice, and requires the G610 anchor line to be unique. If it exits with
"anchor not unique", your Mesa version differs too much. The tilebuffer
sizes/rates in the G78 entry are copied from the G57 model and are unverified
for the G78 (see the comment in the script).

Only this patch lives in the repo; the full Mesa tree is not vendored.
