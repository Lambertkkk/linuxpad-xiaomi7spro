# LinuxPad 构建与部署说明

单容器 Debian 12 桌面（XFCE4 + Chromium + Node.js），通过 Termux:X11 (Lorie) + PRoot + VirGL + PulseAudio 在无 root 的 Android 平板上运行。

## 产物

| 文件 | 体积 | 说明 |
|---|---|---|
| `android/lorie-app/build/outputs/apk/debug/LinuxPad-debug.apk` | 19 MB | 主程序，含 PRoot/VirGL/PulseAudio 原生运行时 |
| `docker/debian12-pad-rootfs.tar.zst` | 760 MB | Debian 12 黄金镜像，首次启动时导入 |

两者都远低于限制（APK < 50MB 不含 rootfs，rootfs ≤ 1GB）。

## 构建流程

镜像不是用 `docker build` 构建的。国内网络下单层失败就要整层重来，几乎不可用。改用**常驻容器 + 幂等分阶段脚本**：

```bash
# 1. 创建构建容器
docker run -d --name lpbuild --network host --platform linux/arm64 \
  debian:bookworm-slim sleep infinity
docker exec lpbuild rm -f /etc/apt/apt.conf.d/docker-clean   # 否则 deb 缓存被清空，断点续传失效

# 2. 分阶段安装（每步可单独重跑，失败不清空已下载的 deb）
bash docker/_stage.sh base      # 基础系统 + locale + 时区
bash docker/_stage.sh xfce      # XFCE4 桌面（不含 xfce4-goodies）
bash docker/_stage.sh browser   # Chromium + 开发工具链
bash docker/_stage.sh node      # Node.js v22.11.0 + pnpm 9
bash docker/_stage.sh user      # dev 用户

# 3. 注入配置 → 导出 → 压缩
bash docker/finalize_rootfs.sh
```

`--network host` 是必须的：Docker 桥接网络的 DNS 会解析到 `198.18.0.x` 这类假 IP，导致所有源站不可达。

### 网络容错

`docker-apt-retry.sh` 和 `build_stage.sh` 里的 `apt_install` 处理了国内网络的两个坑：

- **单次连接偶发黑洞**：超时压到 20–25s，快速轮换镜像，而不是长超时死等。
- **`apt-get update` 部分失败仍返回 0**：这会导致后续 `install` 全部 "Unable to locate package"。校验方式改为用 `apt-cache show` 验证目标包能否真正解析——比检查索引文件大小可靠（apt 会把索引压成 `.lz4`/`.xz`，还可能落在 `partial/`）。

## 桌面启动的四个关键修复

这些都是在 WSL 里用 Docker 实际跑起来才暴露的，真机上同样会出现：

1. **`XDG_RUNTIME_DIR` 属主** —— 必须归 `dev`。由 root 创建时 dbus 报 `owned by uid 0, not our uid 1000` 并拒绝起会话总线。
2. **`/tmp` 下日志文件权限** —— `/tmp` 虽是 1777，但若日志文件已由 root 创建过，dev 再写就是 `Permission denied`，组件静默失败（`xfconfd` 表现为「启动后立即退出」）。日志统一改放 `$XDG_RUNTIME_DIR/logs`。
3. **`XDG_CONFIG_DIRS` 为空** —— PRoot 里没有这个变量，xfce 组件找不到 `/etc/xdg` 下的配置，报 `Unable to load a failsafe session`。
4. **`SESSION_MANAGER` 缺失** —— `xfce4-panel` 会打印 `Failed to connect to the session manager` 后放弃。给一个合成值即可跳过。

因此 `start-desktop.sh` **不用 `xfce4-session` 作为顶层入口**，改为按固定顺序显式拉起：dbus → xfconfd → xfwm4 → xfce4-panel → xfsettingsd。顺序不能乱，`xfconfd` 晚一步 panel 就会 CRITICAL 退出。

## bootstrap 运行时

`android/tools/fetch_bootstrap.sh` 从 Termux aarch64 仓库自动解析依赖闭包，组装自包含 prefix（39 MB）：

- Termux 二进制把 `/data/data/com.termux/files/usr` 硬编码在 RUNPATH 和配置路径里，用 `patchelf` 改写为 `/data/data/com.linuxpad/files/prefix/...` 绝对路径。**不能用 `$ORIGIN`**——bionic linker 对它支持不可靠。
- 所有共享库用 `cp -L` 解引用实体化。符号链接会让 Gradle 的 assets 快照直接失败（`not a regular file`）。
- 只保留 NEEDED 传递闭包内的库，避免 250+ 个无关库撑大 APK。

## 部署到平板

```bash
# 1. 安装 APK
adb install --bypass-low-target-sdk-block \
  android/lorie-app/build/outputs/apk/debug/LinuxPad-debug.apk

# 2. 推送镜像到下载目录
adb push docker/debian12-pad-rootfs.tar.zst /sdcard/Download/

# 3. 授权读取外部存储（首次启动时在应用内点击授权）
```

首次启动进入引导页，选择 `/sdcard/Download/debian12-pad-rootfs.tar.zst` 导入，解压约需 3–5 分钟、占用约 2.7 GB。

### 澎湃 OS 4 必做配置

Android 17 的 phantom process killer 会杀掉 PRoot 子进程，需执行一次：

```bash
adb shell "/system/bin/device_config set_sync_disabled_for_tests persistent"
adb shell "/system/bin/device_config put activity_manager max_phantom_processes 2147483647"
```

## 已知限制

- **无法在 PC 上运行 APK**。`libXlorie.so` 与 VirGL 渲染服务是 arm64-v8a 原生库，依赖 Android `linker64`、Mali GPU 驱动和 `/dev/kgsl` 类设备节点。x86 模拟器即使能跑 arm64 应用，也没有 GPU 直通，VirGL 会退回 llvmpipe 软件渲染。
- **WSL 里验证的是桌面部分**。XFCE、Chromium、Node 已验证可用（截图确认），但 PRoot、VirGL、PulseAudio 这些 Android 特有环节只能在真机验证。
- **镜像内不含 virgl_test_server_android 和 pulseaudio**。这两个由 APK 的 assets 提供，在 App 私有目录运行，因为它们需要 Android 的 EGL/AAudio 接口。
- **`build-essential` 已移除**（省约 110 MB）。需要编译时在容器内 `sudo apt install build-essential`。
- **DRI 模块只留 kms_swrast 本体 + swrast/virtio_gpu 硬链接名**。Mesa 按文件名注册驱动，`GALLIUM_DRIVER=virpipe` 必须通过 `virtio_gpu_dri.so` 找到驱动（与 kms_swrast 同 blob，硬链接零占用）；删掉该名字 VirGL 客户端无法加载硬件驱动（2026-12 实测踩坑）。

## 待完成

- 真机安装与端到端验证（PRoot 启动、VirGL 加速、音频输出、触控与键盘）
- 首次启动引导页的导入进度反馈实测
