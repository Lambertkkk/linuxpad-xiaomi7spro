# Direct Vulkan (PanVK on kbase) in LinuxPad — measured 2026-12-14

Xiaomi Pad 7S Pro 12.5 (Xring O1, Mali-G925-Immortalis **MC16**, DDK
`avalon_r49p1-04eac0`), Debian 12 PRoot guest, Termux:X11 (Lorie).

## Result

A glibc build of the [zenithblue universal PanVK-on-kbase](https://github.com/zenithblue-oss/panvk-kbase-android)
driver enumerates and runs on this device `vkEnumeratePhysicalDevices`
returns `Mali-G925-Immortalis MC16`, driver `panvk`
(Mesa 26.3.0-devel git-795ca7ff3e), Vulkan 1.4.363. The driver talks
directly to the stock Android `mali_kbase` kernel driver via
`/dev/mali0` — no VirGL socket in the path.

Measured on device:

| Test | Result |
|---|---|
| `vulkaninfo --summary` (via `vkapp`) | exit 0; `deviceName=Mali-G925-Immortalis MC16`, `driverName=panvk` |
| vkmark 2025.01 headless 800×600 (13 scenes, `PAN_USE_KRAID=none`) | **Score 1654**, per-scene 1309–1841 FPS (~0.55 ms/frame) |
| `vkcube` windowed on Lorie desktop | renders correctly (screenshot verified) |
| OpenGL via Zink (`GALLIUM_DRIVER=zink`, Mesa 22.3 frontend) | `GL_RENDERER=zink (Mali-G925-Immortalis MC16)`, GL 4.6, glxgears 275–282 FPS (300×300) |

Contrast with the VirGL path (still used for the desktop/compositor):
present-bound at ~26 FPS for a 1600×1200 window regardless of load.
Direct PanVK removes the socket/present bottleneck for Vulkan and
Zink-GL workloads. Chromium WebGL contexts still cannot be created
(ANGLE EGL/X11 init fails — unrelated DRI3 limitation in Lorie), but
`chromium-pad` no longer passes `--disable-gpu`: it uses ANGLE
SwiftShader (`--use-angle=swiftshader`, `--enable-unsafe-swiftshader`,
GPU rasterization; `VK_ICD_FILENAMES` unset so the loader cannot pick
the PanVK ICD for SwiftShader's bundled Vulkan driver). Measured on
a full-screen native-res auto-scroll stress page (dense text +
gradients): `--disable-gpu` software mode 7.6 FPS avg (p95 188 ms)
vs SwiftShader GL 30.3 FPS avg (p95 55 ms) with correct toolbar/page
rendering. WebGL contexts also work through SwiftShader (verified
renderer: `ANGLE (Google, Vulkan 1.3.0 (SwiftShader Device (LLVM
16.0.0)), SwiftShader driver)`, WebGL 2.0) — software-rendered, so
WebGL-heavy sites remain slow. The earlier Vulkan-viz path (`--use-angle=vulkan` +
`Vulkan,DefaultANGLEVulkan,VulkanFromANGLE`, with or without GPU
rasterization / SwiftShader fallback) was faster on paper (25–49 FPS)
but presented through kopper with screen tearing following the
mouse, ghost/black tiles while scrolling and intermittently black
browser toolbars — do not re-enable it for the browser.
`chromium-pad` also forces `--force-device-scale-factor` from the
desktop `/Xft/DPI` (192 → 2): without it the Vulkan path falls back
to DSF 1 (Lorie RandR reports 0mm), laying pages out in a 3200px CSS
viewport with content off-screen, and the profile's saved window
bounds from that era (3200 DIP wide) restore as an oversized window
extending past the right edge. `--start-maximized` guards against
the stale bounds.

## Why not the Alhkxsj fork on this device

[Alhkxsj/mesa](https://github.com/Alhkxsj/mesa) `kbase-20261208`
(PanVK + Zink debs for Debian 13) was developed/tested on MediaTek
MT6991 (Dimensity 9400+, G925 MC12, kbase r49p1). On Xring O1 the
driver creates an instance and its kbase ioctls succeed
(open `/dev/mali0` OK, get-props returns 749 entries, no SELinux
denials, same failure from `runas_app` and desktop `untrusted_app`),
but `vkEnumeratePhysicalDevices` fails silently with
`ERROR_INITIALIZATION_FAILED`. Likely MediaTek-specific props
(SLC/tiler heaps) or GPU-ID/probe expectations rejecting the Xring
`avalon` kbase variant. See `docs/alhkxsj-panvk-issue-draft.md`.

## Install (surgical, reversible — Debian 12 container)

The stock system Mesa is not replaced. Files added, all deletable:

1. **Driver**: `libvulkan_panfrost-glibc-aarch64.so` from zenithblue
   release `panvk-kbase-v26.3.1` →
   `/usr/lib/aarch64-linux-gnu/libvulkan_panfrost.so`, plus ICD
   `/usr/share/vulkan/icd.d/panfrost_kbase_icd.aarch64.json`
   (`library_path` pointing at the installed `.so`, api_version 1.4.363).
2. **libSPIRV-Tools.so**: the driver needs a *shared* SPIRV-Tools;
   Debian 12/13 `spirv-tools` ships only static `.a`. Build it in the
   container (needs g++/cmake/ninja from apt):
   SPIRV-Tools v2025.1 + SPIRV-Headers `vulkan-sdk-1.4.309.0`,
   `cmake -DSPIRV_SKIP_EXECUTABLES=ON -DBUILD_SHARED_LIBS=ON`,
   `ninja SPIRV-Tools-shared` →
   `build/source/libSPIRV-Tools-shared.so` installs as
   `/usr/lib/aarch64-linux-gnu/libSPIRV-Tools.so`.
3. **trixie loader libs**: the driver needs GLIBC_2.38 symbols;
   Debian 12 has 2.36. Extract trixie `libc6`, `libstdc++6`,
   `libdisplay-info2`, `libwayland-client0` debs (temporary trixie
   apt source + `apt-get download <pkg>/trixie`, then remove the
   source) into `/opt/trixie-libs/root`. Programs are launched
   through that loader with `--library-path` — the system glibc is
   untouched.
4. **wl_fixes stub**: `docker/overlay/usr/local/src/wlfixed_stub.c`
   compiled without `-soname` →
   `/usr/lib/aarch64-linux-gnu/wlfixed_stub.so`, loaded via
   `LD_PRELOAD` (X11 WSI never dereferences it; do not use real
   Wayland WSI surfaces with the stub).
5. **zink_dri.so**: restore from the `libgl1-mesa-dri` deb alongside
   `virtio_gpu_dri.so` (see BUILD.md DRI note) so Mesa 22.3's Zink
   frontend can use the PanVK device.
6. **Launcher**: `docker/overlay/usr/local/bin/vkapp` sets the PanVK
   env (`PANVK_KBASE_DEVICE=/dev/mali0`,
   `PAN_KMOD_RESTRICT_TO_BACKENDS=kbase`, `PANVK_KBASE_WSI_NATIVE=1`,
   `PANVK_KBASE_DRI3=raw`, `PAN_I_WANT_A_BROKEN_VULKAN_DRIVER=1`,
   `PAN_USE_KRAID=none`) and both preloads (stub + `libx11_unix_fix`),
   then execs via the trixie loader.

Usage:

```bash
vkapp vulkaninfo --summary
vkapp vkcube
GALLIUM_DRIVER=zink MESA_LOADER_DRIVER_OVERRIDE=zink vkapp ./gl-app
```

Rollback: delete the files from steps 1–2, the ICD json, the stub,
`/usr/local/bin/vkapp` and `/opt/trixie-libs`. Stock Mesa 22.3 files
were never overwritten (backups: `*.bak-mesa22.3` next to replaced
files, if any).

## Desktop-wide default (after vkapp verification)

The in-container glibc was then switched in-place to the trixie
versions (ld-linux, libc, libstdc++, libwayland-client, libnss_*,
libdisplay-info copied from `/opt/trixie-libs/root` over the system
copies; bookworm originals backed up in `/home/dev/glibc-backup-2.36`).
After the swap, plain system-loader launches load the PanVK driver
directly — verified with no loader wrapper involved:
`glxgears` with `GALLIUM_DRIVER=zink` reports
`zink (Mali-G925-Immortalis MC16)` at ~288 FPS (300×300) and
`vulkaninfo --summary` exits 0. DNS/NSS spot checks pass.

The app now defaults the whole desktop session to Zink→PanVK:
the drawer GPU toggle (VirGL/LLVMpipe) was removed, the VirGL server
process is no longer started, and both the proot desktop launch and
`runInContainerAsync` set `GALLIUM_DRIVER=zink` +
`MESA_LOADER_DRIVER_OVERRIDE=zink` + the VK/PAN env above +
`LD_PRELOAD=wlfixed_stub:libx11_unix_fix`. `vkapp` remains available
for binaries built against trixie libraries (e.g. trixie vkmark),
but plain `vulkaninfo`/`vkcube`/`glxgears` in a terminal now use
PanVK/Zink directly without it.

## Limitations

- **xfwm4 compositing must stay OFF under Zink.** With
  `use_compositing=true` under Zink, Mesa's kopper WSI fails with
  `could not create texture from pixmap (4)` on Lorie, xfwm4 exits
  and the wallpaper goes black (device-verified). Keep the overlay
  default `use_compositing=false`. Direct-window GLX apps are
  unaffected (gears/vkcube/Zink all render directly).

- Experimental, non-conformant driver (`panvk is not a conformant
  Vulkan implementation` warning). Expect app-specific glitches.
- Wayland WSI is stubbed out; use X11 surfaces only.
- **KRAID hangs on this device**: with `PAN_USE_KRAID=all`, vkmark
  hangs after the first scene (GPU fault, device-verified) although
  gears/cube/enumeration work. Default is `PAN_USE_KRAID=none`
  (Bifrost C compiler) everywhere (launch_proot, ContainerManager,
  vkapp); only opt into `all` experimentally per-app.
- GLX **PBuffer** rendering crashes Lorie (app died once during
  testing, recovered by relaunch) — avoid PBuffer-based GL apps
  regardless of driver.
- `/dev/mali0` is `0666`; PanVK needs no dma-heap access for
  enumeration (it logs it as info only on this device).
