# 产品与技术规格文档：LinuxPad

> **修订注记（2026-12-15）**：GPU 路线已从 VirGL 改为 PanVK 直连 Vulkan（`/dev/mali0`）+ Zink，
> 抽屉控件、分辨率档位和浏览器渲染方案均已迭代，与本文冲突时以 `BUILD.md` 与
> `docs/panvk-direct-vulkan.md`、`docs/browser-refresh-rate.md` 为准。以下正文保留为立项规格基线。

> **小米平板 7S Pro（玄戒 O1 / 8+256 / Android 17）专属轻量化单容器 Linux APK**

## 1. 项目概述与硬件目标

* **项目目标**：开发一款轻量化 Android APK，在免 Root 的澎湃 OS 4 环境下，通过 **Termux:X11 (Lorie) + PRoot + VirGL + PulseAudio** 运行一套极致流畅、低内存占用、开箱即用的单容器 **Debian 12** 桌面环境。
* **目标设备与精确规格**：
  * **型号**：小米平板 7S Pro（认证型号 `25053RP5CC`，硬件版本 `V1`）
  * **SoC / GPU**：玄戒 O1（3nm 10 核 ARM64）/ Arm Immortalis-G925（**严禁使用 Turnip/Freedreno 驱动，必须走 Mali 原生 GLES3 + VirGL 桥接路线**）
  * **内存与存储**：**8GB 物理内存（+8GB 系统内存扩展） / 256GB 存储**（当前可用约 68GB，容器及工作区需做好体积与内存控制）
  * **屏幕**：12.5 英寸，3200×2136（3:2 比例），144Hz 高刷
  * **系统与内核**：HyperOS `4.0.6.0.XOTCNXM.D02` / **Android 17** / 内核 `6.18.21-android17-5-g284297031c53-abogki553682993-4k`
    * *内核页注记*：已确认内核为标准 **4K 页大小（`-4k`）**，常规 ARM64 二进制与 PRoot/Termux 生态可直接兼容，无需强制进行 16KB ELF 页对齐重编译。
* **核心使用场景**：
  1. **AI 辅助编程**：流畅运行 Antigravity 及各类基于 Electron / Web / CLI 的 AI Coding Agent。
  2. **网页看电视**：通过 Chromium 流畅播放主流视频网站（B站、爱奇艺、YouTube 等），保障音画同步不破音。
* **v1.0 核心原则**：**零卡顿优先、8GB 内存防杀优先、单容器极简、外设即插即用**。v1.0 不自研复杂触屏手势引擎，直接复用 Termux:X11 原生触控板/直触逻辑与虚拟快捷键栏。

## 2. 技术栈与底层硬性约束

* **基础代码库**：直接 Fork 官方 `termux/termux-x11` 仓库进行增量开发。
* **开发语言与 UI**：沿用原生的 **Java + Android View (XML) + C/JNI (`libXlorie.so`)**。
  * **约束**：**禁止引入 Jetpack Compose 或重型跨平台框架**，以将 APK 自身常驻内存压到最低，为 8GB 物理内存多留余量。
* **Gradle 关键配置（严格遵守，不可擅自升级）**：
  * `targetSdkVersion = 28`（**必须锁死 28**，用于绕过 Android 10+ 的 W^X 安全策略，允许 PRoot 与容器内自由执行新安装的二进制文件）。
  * `abiFilters 'arm64-v8a'`（仅编译 64 位 ARM，减小包体体积）。
* **Android 17 安装与运行适配**：
  * Android 17 默认拦截或警告低 `targetSdkVersion` 的 APK 侧载安装。部署与调试时，统一在文档与引导中约定使用 ADB 绕过安装命令：
    ```bash
    adb install --bypass-low-target-sdk-block LinuxPad.apk
    ```
  * 若后续需兼容直接点击安装，仅作为 v2.0 备选方案（将核心可执行文件封装为 `lib*.so` 放入 `jniLibs`），v1.0 坚持 `targetSdkVersion = 28` + ADB 安装以保证容器内 `apt`/`npm`/`pip` 编译出的二进制 100% 可执行。
* **APK 内置原生二进制（存放于 `assets/bootstrap/` 或 `jniLibs/arm64-v8a/`）**：
  * `proot`：必须开启 **Seccomp-BPF** 加速编译，降低 `ptrace` 系统调用拦截损耗。
  * `busybox`：用于轻量脚本执行与基础文件操作。
  * `zstd`：用于多线程高速解压 `.tar.zst` 镜像。
  * `virgl_test_server_android`：基于 EGL/GLES3 的 GPU 加速服务端。
  * `pulseaudio`：带 `module-sles-sink` / `aaudio` 与 `module-native-protocol-tcp`（或 Unix Socket）的精简版音频服务端。

## 3. APK 功能模块设计（v1.0）

### 3.1 首次引导与镜像导入（轻量化壳模式）

* APK 本体不包含 Rootfs（控制在 50MB 以内，方便高频编译调试）。
* **导入流程**：首次打开 App 检测 `/data/data/<pkg>/files/rootfs` 不存在时，进入 `OnboardingActivity`：
  1. 提供“选择本地镜像”按钮（默认定位到 `/sdcard/Download/`，筛选 `*.tar.zst`），解压前检测剩余存储空间（建议 ≥ 10GB）。
  2. 调用内置 `zstd` + `tar` 多线程解压至私有目录，UI 实时展示解压进度条与状态日志。
  3. 页面底部附带 **Android 17 / 澎湃 OS 4 必做配置卡片**，提供一键复制 ADB 命令按钮：
     ```bash
     adb shell "/system/bin/device_config set_sync_disabled_for_tests persistent"
     adb shell "/system/bin/device_config put activity_manager max_phantom_processes 2147483647"
     ```
     并提示用户在澎湃 OS 中完成：App 省电策略设为“无限制”、多任务界面加锁、**保持系统 8GB 内存扩展开启**（作为 OOM/LMK 缓冲层）。

### 3.2 后台守护与进程编排（`LinuxDaemonService`）

* 启动桌面时同步拉起带常驻通知栏的 **Foreground Service**，并申请 `PARTIAL_WAKE_LOCK`，防止切回安卓后台时编译或 Agent 任务被系统挂起。
* 通知栏提供两个快捷操作按钮：**[重启桌面]**、**[彻底停止容器]**（停止时必须递归清理所有子进程，防止残留僵尸进程占用宝贵的 8GB 内存）。
* **标准一键启动链路（目标 3~5 秒进桌面）**：
  1. 启动 `Lorie X11 Server`（监听私有目录 `tmp/.X11-unix/X0`）。
  2. 启动 `virgl_test_server_android`（监听私有目录 `tmp/.virgl_test`）。
  3. 启动 `pulseaudio`（开启匿名本地 TCP `127.0.0.1:4713` 或 Unix Socket，低延迟配置）。
  4. 通过 `ProcessBuilder` 拉起 `proot`，挂载 `/dev`、`/proc`、`/sys`、伪造可写的 `/dev/shm` 以及平板共享目录 `/sdcard/Workspace -> /home/dev/Workspace`，执行容器内 `/usr/local/bin/start-desktop.sh`。

### 3.3 屏幕分辨率与防卡顿调优

* 针对 3200×2136（3:2）屏幕，在侧边悬浮抽屉中提供三个预设档位（循环切换，切换时 DPI 按比例联动保持物理字号）：
  * **流畅档：`1600×1068`**：2×2 整数倍点对点映射，渲染像素量直降 75%。
  * **高清档：`2136×1424`**：适合外接键鼠多窗口对照。
  * **原生档：`3200×2136`（当前默认）**：面板原生分辨率，DPI 192。
* **图形渲染**：无开关，会话默认 Zink→PanVK 直连 Vulkan（见修订注记）。
* **刷新率**：抽屉三档 144Hz 满帧 / 120Hz 均衡 / 60Hz 省电（系统侧上限需按 `docs/browser-refresh-rate.md` 设置）。

### 3.4 交互与极简控制抽屉（`ControlDrawer`）

* 主界面 `MainActivity` 继承并改造自 Termux:X11 的 `LorieActivity`，全屏沉浸式显示，隐藏系统状态栏与导航栏。
* 完整保留 Termux:X11 原生触控/触控板手势、系统软键盘调用、双向剪贴板同步以及物理键鼠透传（接上磁吸键盘/蓝牙鼠标时自动接管快捷键与鼠标右键）。
* 屏幕左侧边缘点击或右滑呼出半透明极简抽屉（`ControlDrawer`）：
  * 顶部状态条：实时显示 **可用内存 / 电量 / 当前刷新率**
  1. 分辨率切换（三档，含原生 3200×2136）、字体缩放 DPI 循环、刷新率三档（144/120/60）
  2. 触控模式三段循环（触控板双指滚动 / 虚拟触控手指直拖 / 原生直触）
  3. 唤起/隐藏系统软键盘、快捷键栏开关、X11 完整偏好设置
  4. 快捷应用：终端、Chromium、SSH 远程控制家用电脑、文件管理器、一键诊断（写 `/home/dev/diagnostics.txt`）
  5. 重启桌面会话、安全关闭容器并退出

## 4. Debian 12 黄金镜像规格（针对 8GB 内存极限调优）

在电脑端通过 `docker build --platform linux/arm64` 构建，并导出压缩为 `debian12-pad-rootfs.tar.zst`（目标压缩体积 ≤ 1GB，解压后 ≤ 3.5GB）。

### 4.1 基础系统与轻量美化 UI

* **基础镜像**：`debian:bookworm-slim`（ARM64）。
* **桌面环境**：**XFCE4 极简版**（仅安装 `xfce4-session`, `xfwm4`, `xfce4-panel`, `xfce4-terminal`, `thunar`, `dbus-x11`，严禁安装 `xfce4-goodies` 全家桶、屏保、电源管理、打印服务与文件索引器，确保桌面空载内存压在 **180MB 以内**）。
* **防卡顿核心配置**：
  * **强制关闭窗口合成器**：在 `xfwm4.xml` 中预设 `<property name="use_compositing" type="bool" value="false"/>`，彻底消除窗口拖动与滚动掉帧。
* **轻量美化方案（美观且低耗）**：
  * **主题与图标**：预装 `arc-theme`（扁平现代暗色主题）+ `papirus-icon-theme` 图标包。
  * **字体**：预装 `fonts-noto-cjk`（中文无乱码）、`fonts-jetbrains-mono`（编程等宽字体），配置清晰的 Fontconfig 抗锯齿。
  * **面板布局**：移除默认冗余顶栏，仅保留底部一条 44px 高度的现代化 Dock 风格面板（左：应用菜单，中：终端/Chromium/文件管理器固定位，右：内存与 CPU 实时占用、音量、时钟）。

### 4.2 预装软件与 8GB 内存防爆参数

> **关键设计**：8GB 物理内存在 Android 17 + 澎湃 OS 4 下实际留给容器的物理 RAM 约 2.5~3.5GB，必须对 Chromium 和 Electron（Antigravity）强制限制进程数与堆内存，防止触发系统 LMK 强杀。

* **网页看电视（Chromium 内存受限流畅版）**：
  * 安装 Debian 官方源 `chromium`（纯 apt 版，无 Snap）。
  * 编写封装启动脚本 `/usr/local/bin/chromium-pad`，默认附加防崩与内存限制参数：
    ```bash
    chromium \
      --no-sandbox \
      --disable-dev-shm-usage \
      --enable-gpu-rasterization \
      --ignore-gpu-blocklist \
      --autoplay-policy=no-user-gesture-required \
      --renderer-process-limit=3 \
      --disable-background-networking \
      --disk-cache-size=104857600 \
      "$@"
    ```
* **编程与 AI Agent 基础环境**：
  * 基础工具链：`git`, `curl`, `wget`, `ca-certificates`, `unzip`, `build-essential`, `ripgrep`, `fd-find`, `tmux`, `openssh-client`。
  * 运行时：`python3`, `python3-pip`, `python3-venv`、`nodejs`（LTS 版本，含 `npm`/`pnpm`）。
  * **Antigravity / Electron 应用兼容层与内存护栏**：
    * 预装 Electron 运行必需的共享库（`libnss3`, `libatk1.0-0`, `libatk-bridge2.0-0`, `libcups2`, `libdrm2`, `libxkbcommon0`, `libxcomposite1`, `libxdamage1`, `libxfixes3`, `libxrandr2`, `libgbm1`, `libasound2`）。
    * 提供通用 Electron/Agent 启动封装脚本 `/usr/local/bin/run-agent-app`，自动追加防崩溃与 V8 堆内存上限参数：
      ```bash
      NODE_OPTIONS="--max-old-space-size=1536" \
      exec "$@" --no-sandbox --disable-gpu-sandbox --disable-dev-shm-usage --js-flags="--max-old-space-size=1536"
      ```
* **本地化与全局环境变量**：
  * Locale：`zh_CN.UTF-8`、`en_US.UTF-8`，时区：`Asia/Shanghai`。
  * 环境变量：`DISPLAY=:0`、`PULSE_SERVER=127.0.0.1:4713`、`MOZ_FAKE_NO_SANDBOX=1`、`NODE_OPTIONS="--max-old-space-size=1536"`。

## 5. 工程目录结构规范

```text
LinuxPad/
├── docker/
│   ├── Dockerfile                 # 构建 ARM64 Debian 12 黄金镜像
│   ├── build_rootfs.sh            # 导出容器文件系统并用 zstd 压缩为 debian12-pad-rootfs.tar.zst
│   └── overlay/                   # 预置的 XFCE4 零合成器美化配置、start-desktop.sh、chromium-pad、run-agent-app
└── android/                       # Fork 自 termux-x11
    └── app/src/main/
        ├── assets/
        │   ├── bootstrap/         # proot, busybox, zstd, virgl_test_server, pulseaudio
        │   └── scripts/           # init_rootfs.sh, launch_proot.sh
        ├── cpp/                   # 保留 termux-x11 原生 libXlorie.so JNI 代码
        └── java/com/linuxpad/
            ├── MainActivity.java        # 改造自 LorieActivity，集成 ControlDrawer
            ├── OnboardingActivity.java  # 首次镜像导入与 Android 17 / ADB 引导页
            ├── LinuxDaemonService.java  # 前台保活服务与 4 进程生命周期管理
            └── ContainerManager.java    # 解压、目录挂载、PRoot 命令拼装
```

## 6. 给 AI 开发者的分阶段实施指令（Milestones）

请严格按以下 3 个阶段顺序交付，每阶段确保可独立编译与验证：

### 阶段一：构建 Debian 12 黄金镜像脚本（`docker/`）

* 输出完整的 `Dockerfile`、`build_rootfs.sh` 及 `overlay/` 下的 XFCE4 零合成器美化配置、`chromium-pad`、`run-agent-app` 与 `start-desktop.sh`。
* **验收标准**：在主机运行 `build_rootfs.sh` 能成功产出 ARM64 的 `debian12-pad-rootfs.tar.zst`（压缩体积 ≤ 1GB）。

### 阶段二：搭建 Android 壳工程与核心进程管理（`android/`）

* 基于 `termux-x11` 工程，实现 `OnboardingActivity`、`ContainerManager` 和 `LinuxDaemonService`。
* 完成本地 `.tar.zst` 导入解压、VirGL + PulseAudio + Lorie + PRoot 并行拉起，以及通知栏安全退出清理。
* **验收标准**：APK 编译通过且 `targetSdkVersion=28`；在 Android 17 上通过 `adb install --bypass-low-target-sdk-block` 安装后，导入镜像点击启动，5 秒内成功渲染出 XFCE4 桌面且空载内存占用极低、退出无残留僵尸进程。

### 阶段三：集成主画布与极简控制抽屉

* 在 `MainActivity` 中接入 `ControlDrawer`，实现实时内存显示、`1600×1068` / `2136×1424` 分辨率热切换、VirGL 开关切换与配置持久化。
* **验收标准**：Chromium 播放 B 站/YouTube 1080P 视频画面流畅、音画同步；在 8GB 内存环境下运行基于 Electron 的 AI Coding Agent 不发生 `/dev/shm` 崩溃或轻易触发系统 LMK 强杀。

## 7. 关键避坑清单（开发时必须逐项核对）

1. **Android 17 侧载安装与 SDK 约束**：严禁将 `targetSdkVersion` 升级到 29 及以上；在 Android 17 上安装必须使用 `adb install --bypass-low-target-sdk-block` 绕过低目标版本拦截。
2. **8GB 内存防杀红线**：严禁在镜像里安装冗余桌面组件；Chromium 必须限制渲染进程数，Node/Electron 应用必须通过 `--max-old-space-size=1536` 封顶堆内存；在平板系统设置中保持开启 8GB 内存扩展以提供 OOM 缓冲。
3. **伪造 `/dev/shm`**：必须在 PRoot 启动参数中绑定可写的 `/dev/shm`（指向容器内 `tmp` 目录），否则 Chromium 和 Antigravity 等 Electron 应用会直接段错误崩溃。
4. **PRoot 性能与进程清理**：必须开启 PRoot 的 Seccomp 加速（确保不设置 `PROOT_NO_SECCOMP=1`），并在 `launch_proot.sh` 中做好 `trap` 信号捕获，防止关闭 App 后后台残留孤儿进程。
5. **玄戒 O1 GPU 路线**：严禁引入任何高通 Turnip 驱动配置，图形加速统一通过 `virgl_test_server_android` + `GALLIUM_DRIVER=virpipe` 实现。