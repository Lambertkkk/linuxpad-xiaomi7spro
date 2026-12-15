# LinuxPad 构建与部署说明

小米平板 7S Pro（25053RP5CC，玄戒 O1 / Mali-G925-Immortalis MC16）专属：
单容器 Debian 12 桌面，通过 Termux:X11 (Lorie) + PRoot 在免 Root 的 Android 17 上运行 XFCE4。
GPU 走 **PanVK 直连 Vulkan（zenithblue 驱动直连 `/dev/mali0`）**，OpenGL 经 Zink 转发到同一驱动；
旧 VirGL 资产仍在 APK assets 中但已不启用（见 `docs/panvk-direct-vulkan.md`）。

## 产物

| 文件 | 体积 | 说明 |
|---|---|---|
| `android/lorie-app/build/outputs/apk/debug/LinuxPad-debug.apk` | 43 MB | 主程序，含 PRoot/PulseAudio 原生运行时（targetSdk 28，arm64） |
| `docker/debian12-pad-rootfs.tar.zst` | 约 562 MB（旧构建，含 PanVK 栈后会变大） | Debian 12 黄金镜像，首次启动时导入 |

## 构建镜像（WSL + Docker，arm64）

镜像不用 `docker build`（国内网络单层失败代价高），改用常驻构建容器 + 分阶段脚本，
每步可单独重跑、失败不清空已下载的 deb：

```bash
# 1. 创建构建容器（--network host 必须：桥接网络 DNS 会解析到假 IP）
docker run -d --name lpbuild --network host --platform linux/arm64 \
  debian:bookworm-slim sleep infinity
docker exec lpbuild rm -f /etc/apt/apt.conf.d/docker-clean

# 2. 分阶段安装（base/xfce/browser/node/user；网络容错见 docker-apt-retry.sh）
bash docker/_stage.sh base
bash docker/_stage.sh xfce
bash docker/_stage.sh browser
bash docker/_stage.sh node

# 3. 收尾：user 阶段 + overlay 注入 + PanVK GPU 栈 + 瘦身 + 导出压缩
bash docker/finalize_rootfs.sh
```

`finalize_rootfs.sh` 的关键步骤：

1. 跑 `build_stage.sh user` 建 dev 用户；
2. 注入 `docker/overlay/`（XFCE 配置、start-desktop.sh、chromium-pad、vkapp、wlfixed_stub 源码等）；
3. **安装 PanVK GPU 栈**（`docker/install-panvk.sh`，幂等）：下载 zenithblue
   `panvk-kbase-v26.3.1` glibc 驱动（sha256 校验）+ ICD、libSPIRV-Tools.so（trixie deb 或源码构建兜底）、
   编译 wlfixed_stub、把 trixie 的 ld/libc/libm/libstdc++/libwayland/libdisplay-info/NSS 库就位替换
   （bookworm 原件备份在 `/home/dev/glibc-backup-2.36`）、刷新 ld.so 缓存、兜底恢复 `zink_dri.so`；
4. 瘦身：清 apt 缓存与构建残留；DRI 只留 `kms_swrast` 本体 + `swrast`/`virtio_gpu` 硬链接名
   （Mesa 按文件名注册驱动，与本体同 blob 零占用）+ **`zink_dri.so`**（桌面默认走 Zink，删了前端驱动就没了）；
5. `docker export` + `zstd -19` 压缩，体积上限 1GB。

镜像制作细节与坑：`docs/panvk-direct-vulkan.md`（含实测数据与限制清单）。

## 构建 APK

```powershell
cd android
.\gradlew.bat :lorie-app:assembleDebug
# 产物: lorie-app/build/outputs/apk/debug/LinuxPad-debug.apk
```

bootstrap 运行时（proot/pulseaudio/busybox/zstd 等 39MB）由
`android/tools/fetch_bootstrap.sh` 从 Termux 仓库组装并 patchelf 改写 RUNPATH，
已在 `assets/bootstrap/` 中，直接参与打包，不要用 `$ORIGIN`（bionic linker 不可靠）。

## 部署到平板

```bash
# 1. 安装 APK（targetSdk 28 需绕过侧载拦截）
adb install --bypass-low-target-sdk-block LinuxPad-debug.apk

# 2. 推送镜像到下载目录，首次启动在应用内选择导入（解压约 3–5 分钟）

# 3. 澎湃 OS 4 必做：关掉 phantom process killer（否则 PRoot 子进程会被杀）
adb shell "/system/bin/device_config set_sync_disabled_for_tests persistent"
adb shell "/system/bin/device_config put activity_manager max_phantom_processes 2147483647"

# 4. 144Hz（可选但推荐）：系统刷新率上限默认 120，改法见 docs/browser-refresh-rate.md
#    adb 设置 miui_refresh_rate 等键后，抽屉的刷新率档位才真正生效到 144Hz
```

## 运行时要点

- **会话启动** (`docker/overlay/usr/local/bin/start-desktop.sh`)：不走 xfce4-session，
  固定顺序显式拉起 dbus → xfconfd → xfwm4 → panel → xfsettingsd → xfdesktop，
  组件就绪轮询探活，看门狗每 2 秒检查存活并自动重启（panel/xfconfd 反复失败则结束会话让上层重拉整链）。
  会话以 guest root 身份运行（PanVK kopper 交换链只在 uid=0 时能建，宿主仍是 app uid）。
- **GPU 环境**：会话与抽屉拉起的程序统一注入 `GALLIUM_DRIVER=zink`、PanVK ICD 与 PAN_* 变量、
  `PAN_USE_KRAID=none`（KRAID 模式在本机型会挂死 vkmark，见 panvk 文档）、双 LD_PRELOAD
  （wlfixed 桩 + libx11_unix_fix）。终端里裸跑 `vulkaninfo`/`glxgears`/`vkcube` 即硬件加速。
- **浏览器** (`chromium-pad`)：ANGLE SwiftShader（软件 Vulkan 光栅化）+ GPU 光栅化，
  `--enable-unsafe-swiftshader`，DSF 按桌面 `/Xft/DPI` 推导（192→2x），`--start-maximized`；
  滚动实测约 30 FPS（压力页），WebGL 2.0 上下文可用（软件渲染）。不要改回 PanVK Vulkan 合成路径
  （撕裂/残留/黑块，见 panvk 文档）。渲染器上限 6、磁盘缓存 256MB。
- **左侧抽屉**：分辨率三档（原生 3200×2136 默认，切换时 DPI 按比例联动）、DPI 循环、
  刷新率三档（144 满帧 / 120 均衡 / 60 省电）、触控三模式（触控板双指滚动 / 虚拟触控 / 原生直触）、
  软键盘、快捷键栏、终端/Chromium/SSH（winpc)/文件管理器、一键诊断（写 `/home/dev/diagnostics.txt`）、
  重启会话、安全退出。状态条显示可用内存、电量、当前刷新率。
- **已知限制**：xfwm4 合成必须关闭（Zink 下 kopper 纹理失败会黑屏）；GLX PBuffer 会弄崩 Lorie；
  Wayland WSI 只有桩（纯 Wayland 软件打不开窗口）；浏览器无硬件合成（见上）；
  vkmark 全量套装在第二个场景后挂死（单场景正常，驱动问题）。

## 历史坑（仍须遵守）

1. **`XDG_RUNTIME_DIR` 属主**：与实际运行 uid 不符时 dbus 拒绝起会话总线。
2. **`/tmp` 日志权限**：root 先建的日志文件会让 dev 写失败导致组件静默退出；日志统一放 `$XDG_RUNTIME_DIR/logs`。
3. **`XDG_CONFIG_DIRS` 为空**：PRoot 里没有它，xfce 组件找不到 `/etc/xdg` 配置会黑屏。
4. **`SESSION_MANAGER` 缺失**：panel 会打印连接失败并放弃；给合成值即可。
5. **`xfconfd` 必须先就绪**：panel 启动瞬间就要连它，晚一步 CRITICAL 退出（现用轮询探活确认）。
