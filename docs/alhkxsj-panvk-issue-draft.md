# Issue 草稿（提交到 https://github.com/Alhkxsj/mesa/issues ）

## 标题建议

PanVK kbase: vkEnumeratePhysicalDevices fails silently on Xring O1 (Immortalis-G925 MC16, avalon_r49p1 kbase)

## 正文

**Device**
- Xiaomi Pad 7S Pro 12.5 (model `25053RP5CC`, codename `violin`)
- SoC: Xring O1 (XRing), GPU: Immortalis-G925 **MC16**
- GPU driver (stock Android): `avalon_r49p1-04eac0`
  (SurfaceFlinger reports: `Mali-G925-Immortalis, OpenGL ES 3.2 v1.r49p1-04eac0`)
- `/dev/mali0`: `crw-rw-rw- system:graphics`, world-writable
- Vendor Vulkan ICD present: `/vendor/lib64/hw/vulkan.mali.so`

**Software under test**
- `mesa-panvk-kbase 26.3.0~devel+kbase20261208-11` (release `kbase-20261208`)
  and the matching `mesa-panfrost-gl-kbase` Zink stack
- Environment: Debian 12 (glibc 2.36) PRoot container on Android 17
  (LinuxPad / Termux:X11 Lorie). The debs declare `libc6 (>= 2.38)`, so for
  testing I extracted the package contents and ran the driver through a
  temporary trixie (glibc 2.41) loader from an extracted libc6 deb. All
  library dependencies resolve this way; this is only the test harness,
  the failure below is inside device enumeration.
- `vulkaninfo 1.3.239` (Debian bookworm vulkan-tools), loader 1.3.239

**Environment used**

```
PANVK_KBASE_DEVICE=/dev/mali0
PAN_KMOD_RESTRICT_TO_BACKENDS=kbase
PANVK_KBASE_WSI_NATIVE=1
PANVK_KBASE_DRI3=raw
PAN_USE_KRAID=all   (also tried =none, same result)
MESA_DEBUG=all
VK_ICD_FILENAMES=<extracted panfrost_kbase_icd.aarch64.json>
```

**Symptom**

Instance creation succeeds, then physical device enumeration fails with
no driver log output explaining why:

```
MESA: info: panvk_debug: startup|nir|trace|sync|...
MESA: info: Created an instance
ERROR: [Loader Message] Code 0 : setup_loader_term_phys_devs:
  Failed to detect any valid GPUs in the current config
ERROR at ./vulkaninfo/vulkaninfo.h:237:
  vkEnumeratePhysicalDevices failed with ERROR_INITIALIZATION_FAILED
```

Reproduced identically:
- from a `run-as` proot (SELinux `runas_app` domain), and
- from the desktop terminal inside the app (SELinux `untrusted_app`),
so a domain/permission difference is ruled out. `logcat` shows no
AVC denials mentioning mali/dma/heap during the failing runs.

**strace evidence**

The driver opens `/dev/mali0` successfully and its early kbase ioctls
all succeed, then enumeration aborts silently:

```
openat(AT_FDCWD, "/dev/mali0", O_RDWR|O_CLOEXEC) = 3
ioctl(3, _IOC(_IOC_READ|_IOC_WRITE, 0x80, 0x34, 0x4),  ...) = 0
ioctl(3, _IOC(_IOC_WRITE,       0x80, 0x1,  0x4),  ...) = 0
ioctl(3, _IOC(_IOC_WRITE,       0x80, 0x3,  0x10), ...) = 749   (twice)
ioctl(3, _IOC(_IOC_READ|_IOC_WRITE, 0x80, 0x5, 0x20), ...) = 0
ioctl(3, _IOC(_IOC_WRITE,       0x80, 0x7,  0x8),  ...) = 0
```

No failed ioctls, and the driver never opens `/dev/dma_heap/*` before
failing. `MESA_DEBUG=all` prints the panvk_debug category list and
"Created an instance", but no startup/probe failure lines afterwards —
is there another env var to get the device-probe failure reason
(e.g. a kbase-probe debug flag)?

**Comparison that works on the same device**

The zenithblue universal PanVK build (`libvulkan_panfrost-glibc-aarch64.so`,
Mesa 26.3.0-devel git-795ca7ff3e) enumerates this GPU fine through the
same `/dev/mali0`:

```
kbase: CSF driver, uAPI version 1.30, page_size=4096
panvk: gpu_id 0xd8300015 variant 0x4 arch v13 model Mali-G725/G925
deviceName = Mali-G925-Immortalis MC16, driverName = panvk, apiVersion = 1.4.363
```

and vkmark/vkcube/Zink all run on it. So the kernel interface is
reachable and props are readable; my guess is the probe rejects the
Xring `avalon` kbase props (your tested target is MediaTek
MT6991/Dimensity 9400+ MC12; this device is Xring O1 MC16 with the
Xring-customized kbase branch `avalon_r49p1-04eac0`).

**Questions**

1. Is GPU acceptance keyed off the GPU ID (`0xd8300015`), the kbase
   props (core count MC16 vs MC12, MediaTek SLC/tiler-heap props), or a
   per-SoC profile table?
2. Is there a debug env to log why enumeration rejects the device?
3. Any plans for an Xring/avalon profile? Happy to test builds on this
   device and share logs.

Happy to provide full strace / vulkaninfo logs and to test candidate
builds. Thanks for the G925 work — the driver clearly works on
Dimensity; would love to get it running on Xring too.
