# LinuxPad 进度记录

最后更新：2026-12-15

## 2026-12-15（当前状态，以此节为准）

- **GPU 已直连**：桌面会话默认 Zink → PanVK（zenithblue v26.3.1 直连 `/dev/mali0`），
  VirGL 停用。终端裸跑 `vulkaninfo`/`vkcube`/`glxgears` 即硬件加速；
  vkmark 单场景 cube 1342 FPS（800×600）、原生分辨率 751 FPS。
  细节与限制见 `docs/panvk-direct-vulkan.md`；构建脚本已把 GPU 栈固化进
  `docker/finalize_rootfs.sh` + `docker/install-panvk.sh`（待下次重打包镜像验证）。
- **浏览器**：ANGLE SwiftShader（软件 Vulkan 光栅化），滚动约 30 FPS（压力页），
  WebGL 2.0 可用（软件渲染）。DSF 按 `/Xft/DPI` 推导强制 2x 并默认最大化，
  修掉了 1x 时代存档的超大窗口尺寸。PanVK Vulkan 合成路径已放弃（撕裂/残留/黑块）。
- **显示**：原生 3200×2136 + DPI 192 联动 + 144Hz（系统 `miui_refresh_rate` 已设 144，
  见 `docs/browser-refresh-rate.md`）；抽屉刷新率三档 144/120/60。
- **抽屉**：状态条（内存/电量/刷新率）、三段触控模式（修了之前标签反转的 bug）、
  SSH 一键连家用电脑（winpc 别名）、文件管理器、一键诊断写 `/home/dev/diagnostics.txt`。
- **桌面会话**：start-desktop.sh 改为就绪轮询 + 组件看门狗自愈（细节见 BUILD.md）。
- 下方 2026-11-27 的记录为历史（含当时的 dsh 未决问题与密钥泄露提醒），
  Node/dsh/witness 等手工安装状态以设备为准，未全部沉淀进镜像构建。

## 已完成（2026-11-27 及以前，历史记录）

### 交付物
| 文件 | 体积 | 状态 |
|---|---|---|
| `android/lorie-app/build/outputs/apk/debug/LinuxPad-debug.apk` | 43 MB | 已装到平板，桌面可跑 |
| `docker/debian12-pad-rootfs.tar.zst` | 760 MB | 已导入平板 |
| `BUILD.md` | — | 构建与部署说明 |

### 平板实机状态（25053RP5CC）
- LinuxPad 已安装运行，`proot` + `virgl_test_server_android` + `pulseaudio` 三个进程正常
- rootfs 已导入，桌面实测可用：壁纸、Thunar、任务栏、时钟、Chromium 均正常
- 截图证据：见会话记录（`xfwm4`/`xfce4-panel`/`chromium` 均在运行）

### Node 升级
- 容器内 Node 从 `22.11.0` → **`22.23.5`**（arm64）
- 旧版备份在 `rootfs/usr/local/bin/node.22.11.0.bak`
- 升级原因：`commander@15.1.0` 要求 `>=22.12.0`，witness 要求 `>=22.19`

### witness 已装好并验证通过
- 位置：容器内 `/home/dev/witness`
- 版本 `0.2.0`，`--help` 正常
- **LongCat 端到端实测通过**：`node dist/cli.js --print '回答两个字：成功'` → 返回「成功」
- 配置：`.env` 中 `HARNESS_PROVIDER=longcat`，`LONGCAT_API_KEY` 已写入
- 关键坑：pnpm 的 `node_modules` 是指向 `C:\Users\...` 的绝对路径 Junction，
  直接打包到平板会全部断链。必须用 `cp -rL` 解引用成实体目录（已解决，最终包 8.4 MB 零符号链接）

### dsh 已安装
- 位置：`/usr/local/bin/dsh`，版本 `0.2.0-rc.2`
- `dsh --version` 正常输出
- arm64 原生模块齐全：`koffi`、`sharp`、`node-addon-system`
- profile `pad` 已创建于 `/home/dev/.dsh/profiles/pad/`
  - `cordis.patch.yml` 配置了 LongCat（`LongCat-2.5` / `2.5-Preview` / `2.0`）
  - `.credentials.yaml` 已写 `LONGCAT_API_KEY`，权限已修为 600

## 明天待办

### dsh 的最后一个问题
`dsh --profile pad --print 'hi'` 会 **挂起直到超时（RC=124），无任何输出**。

已排除：
- ✅ 凭据文件权限（666 → 600，报错已消失）
- ✅ Node 版本（22.23.5 满足要求）
- ✅ `dsh --version` 正常
- ✅ `--dump-config` 能正常输出完整 profile 树（说明配置解析没问题）

未排除的方向：
1. **`--print` 不是 dsh 的参数** —— `dsh` 自身的 help 只列了 `--profile`/`--patch`/`--dump-config` 等，
   说明 `--print` 是传给「被启动的 app」的参数。当前 profile 只装了 `@deepseek-ai/dsh-base`，
   **没有装任何 app bundle**（如 `dsh-web-app` / TUI app），所以启动后无处可去，静默挂起。
   → 明天应先 `dsh --profile pad --help` 看该 profile 支持哪些 app 参数，
     或考虑改用 `--from-default-profile` 从官方模板初始化（模板自带 app bundle）。
2. profile 缺少 `agent-default-model` 之外的必需条目（如 session-store、tool 集）

### 建议排查顺序
```sh
# 1. 看官方模板有哪些 profile 可用
dsh --from-default-profile <name> --profile pad2

# 2. 或直接装 web app bundle 后用浏览器访问
cd /home/dev/.dsh/profiles/pad
npm install @deepseek-ai/dsh-web-app
# 然后 dsh --profile pad 应启动 web 服务
```

### 其他遗留
- 平板上有 28.8 MB 旧 core dump：
  `rootfs/home/dev/qemu_xfce4-session_20261126-195629_101.core`（可删）
- **API key 泄露**：Antigravity 会话 `79905039` 的 transcript 把
  `.credentials.yaml` 全文打印进了日志，现存在
  `~/.gemini/antigravity/brain/79905039-.../.system_generated/logs/chunks/transcript/`。
  建议轮换 DeepSeek / DashScope / Gemini / LongCat / NVIDIA 密钥。

## 常用命令

### 进入容器执行命令
```sh
adb push <script>.sh /data/local/tmp/
adb shell "chmod 755 /data/local/tmp/<script>.sh; run-as com.linuxpad sh /data/local/tmp/<script>.sh"
```

### 脚本内跑容器命令的模板
```sh
F=/data/data/com.linuxpad/files
export LD_LIBRARY_PATH=$F/prefix/lib
export PROOT_LOADER=$F/prefix/libexec/proot/loader
export PROOT_TMP_DIR=$F/tmp
"$F/prefix/bin/proot" --link2symlink -0 -r "$F/rootfs" -b /dev -b /proc -b /sys -w /home/dev \
  /usr/bin/env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin HOME=/home/dev \
  /bin/bash -c "你的命令"
```

### 坑
- `run-as` 下 heredoc 会失败（`can't create temporary file`）→ 改用 base64 写入
- Android toybox `tar` 解不出 GNU tar 的大文件 → 用容器内 `busybox tar` 或 proot 内的 `tar`
- Windows 的 `tar` 会漏掉 node 大二进制 → 用 WSL 原生 `tar`
- 必须显式传 `PATH`，否则 `node`/`dsh` 全找不到
