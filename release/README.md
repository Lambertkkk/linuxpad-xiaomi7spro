# LinuxPad v1.0.0

小米平板 7S Pro（`25053RP5CC`）单容器 Debian 12 桌面，免 Root。
Termux:X11 (Lorie) + PRoot + VirGL + PulseAudio。

## 文件

| 文件 | 体积 | 说明 |
|---|---|---|
| `LinuxPad-v1.0.0.apk` | 43.0 MB | 主程序，含内置引导二进制 |
| `debian12-pad-rootfs.tar.zst` | 562.4 MB | Debian 12 桌面镜像 |

两个文件都需要，APK 里不含 rootfs。

## 安装

```bash
adb install --bypass-low-target-sdk-block LinuxPad-v1.0.0.apk
adb push debian12-pad-rootfs.tar.zst /sdcard/Download/
```

然后打开 App → 按引导导入镜像（约 3-5 分钟）→ 自动进桌面。

首次导入后，**以后打开 App 会自动启动容器**，不需要手动操作。

## 这一版修了什么

### 1. 黑屏 / 容器不自动启动（已修）

**根因**：`LinuxDaemonService` 用 `AtomicBoolean running` 表示容器状态，但只有
`stopAllProcesses()` 会把它复位。容器进程意外死亡时标志卡在 `true`，
`onStartCommand` 里的 `running.compareAndSet(false, true)` 永远返回 false，
整条启动链被跳过 → 黑屏、`not connected`。

**修复**：
- 新增 `prootProcess` 字段，`isContainerRunning()` 直接检查进程 `isAlive()`
- `MainActivity.onResume()` 调用 `ensureContainerRunning()`，回到前台自动补启动
- 新增 `bootInFlight` 原子标志，防止 `onCreate` 与 `onResume` 拉起两套容器
- `startLorieX11IfNeeded` 增加 X server 握手探测（1.5s 超时），
  事件循环卡死时能识别并重启，不再因为线程 `isAlive()` 为 true 而永久卡住

### 2. 窗口关不掉 / 留残影（已修）

**根因**：桌面背景没有所有者。原来用 `feh --bg-fill` 只往根窗口画一次图，
没有进程负责重绘。窗口关闭后 XFCE 不重绘该区域，旧像素留在屏幕上，
表现为「关不掉 / 留一点页面」。

**修复**：安装 `xfdesktop4` 接管根窗口，它是背景的所有者，窗口销毁时自动重绘。
壁纸也改由 `xfdesktop` 管理（配置见 `xfce4-desktop.xml`），不再依赖 `feh`。

> 注意：平板报的显示器名是 `monitorbuiltin`，不是常见的 `monitor0`。
> `xfce4-desktop.xml` 已同时覆盖 `monitor0`~`monitor9`、`monitorDefault`、`monitorbuiltin`。

### 3. 浏览器首页（已设为 Bing）

```yaml
homepage: https://www.bing.com/
homepage_is_newtabpage: false
show_home_button: true
startup_urls: [https://www.bing.com/]
```

`startup_urls` 让每次打开浏览器直接进 Bing，不只是点主页按钮才去。

### 4. Node.js 升级（22.11.0 → 22.23.5）

`commander@15` 要求 `>=22.12.0`，旧版会导致 dsh 静默退出。
同时满足 witness 的 `>=22.19` 要求。旧版备份在 `/usr/local/bin/node.22.11.0.bak`。

## 已装好的工具

| 工具 | 位置 | 说明 |
|---|---|---|
| `witness` | `/usr/local/bin/witness` | 你的 agent harness，已配 LongCat，实测通过 |
| `dsh` | `/usr/local/bin/dsh` | 0.2.0-rc.2，profile `pad` 已配 LongCat |
| `turbo` | `/usr/local/bin/turbo` | `taskset -c 4-9`，绕开小核跑重负载 |
| `chromium-pad` | `/usr/local/bin/chromium-pad` | 带 PRoot 适配参数的 Chromium |
| `epiphany-pad` | `/usr/local/bin/epiphany-pad` | 轻量浏览器（WebKitGTK） |

### 关于 dsh

`dsh --profile pad` 目前会挂起无输出。原因是 profile 只装了 `@deepseek-ai/dsh-base`，
**没有装任何 app bundle**（如 `dsh-web-app`）。`--print` 是传给被启动 app 的参数，
没有 app 就无处可去。需要补装：

```bash
cd ~/.dsh/profiles/pad && npm install @deepseek-ai/dsh-web-app
```

`witness` 不受影响，可以正常用。

## 镜像内容

- Debian 12 (bookworm) arm64，usrmerge 布局
- XFCE 4.18：`xfwm4` / `xfce4-panel` / `xfdesktop` / `xfsettingsd` / `xfconfd`
- 主题：Materia-dark-compact + Papirus-Dark + JetBrains Mono
- 顶部 32px 状态栏 + 底部 54px 居中悬浮 Dock（自动隐藏）
- 浏览器：Chromium + Epiphany（WebKitGTK）
- Node 22.23.5 + npm 10.9.9 + pnpm + corepack
- 中文字体、`fcitx` 输入法依赖

清理掉了 apt 缓存、npm 缓存、Chromium 缓存、core dump，
所以比上一版镜像小 197 MB（760 → 562 MB）。

## 已知限制

**1. 新进程可能连不上 X server**

PRoot 下 X socket 偶尔会变成「陈旧 socket」：文件还在，但连接报
`No such file or directory`。已运行的组件不受影响（画面正常），
但新启动的 GUI 程序可能连不上。

遇到这种情况：点左侧 `›` 把手 →「重启桌面会话」即可。

**2. Chromium 走 CPU 渲染**

Lorie X11 不支持 DRI3/Present 帧交换，Chromium 的 GPU 合成会卡灰屏，
因此固定用 `--disable-gpu`。VirGL 加速对 `glxgears` / `es2_info`
这类直接走 GLX 的程序有效（实测 `virgl (Mali-G925-Immortalis)`，164 FPS），
但 Chromium 用不上。

**3. 镜像不可完全复现**

平板上的 rootfs 是通过运行时 `apt install` 改出来的（epiphany、feh、gcc 等），
没有走 Docker 构建流程。本镜像已从平板实际状态导出，
所以内容与平板一致，但项目里的 `docker/build_stage.sh` 构建不出同样的结果。

## 源码改动

```
android/lorie-app/src/main/java/com/linuxpad/
  LinuxDaemonService.java   # 容器状态检测、并发保护、X server 健康探测
  MainActivity.java         # onResume 自动补启动
docker/overlay/
  usr/local/bin/start-desktop.sh              # xfdesktop 接管背景
  etc/xdg/xfce4/xfconf/xfce-perchannel-xml/
    xfce4-desktop.xml                          # 壁纸 + 桌面图标配置
  usr/local/src/libx11_unix_fix.c             # X11 socket 垫片（方向已修正）
```

### libx11_unix_fix.c 的方向问题

这个 shim 把 X11 连接重定向到正确 socket。**方向不能搞反**：

- 正确：抽象地址 `@/tmp/.X11-unix/X0` → 实体路径 `/tmp/.X11-unix/X0`
- 错误：实体 → 抽象（会把正常连接改写成被 SELinux 拒绝的抽象地址，桌面全黑）

曾经改错一次，导致所有组件报 `Cannot open display`。已修正并有注释说明。
