#!/usr/bin/env bash
# LinuxPad 桌面启动器：在 PRoot 容器内以 dev 用户拉起 XFCE4 桌面。
#
# 为什么不用 xfce4-session 作为顶层入口：
#   PRoot 下没有 init / consolekit / logind，xfce4-session 的 failsafe 会话发现
#   依赖 dbus 激活与 session 定义目录，实测会黑屏或报
#   "Unable to load a failsafe session ... XDG_CONFIG_DIRS is set incorrectly"。
#   改为按固定顺序显式拉起组件，行为确定、日志可查、失败点清晰。
#
# 启动顺序（顺序不能乱）：
#   1. dbus 会话总线  —— xfconf/panel/chromium 都依赖
#   2. xfconfd        —— panel 启动瞬间就要连它，晚一步就 CRITICAL 退出
#   3. xfwm4          —— 窗口管理器，panel 会检查它是否在运行
#   4. xfce4-panel    —— 任务栏，作为会话主进程
#   5. xfsettingsd    —— 主题/字体/DPI
set -uo pipefail

export DISPLAY="${DISPLAY:-:0}"
export LD_PRELOAD="${LD_PRELOAD:-/usr/local/lib/libx11_unix_fix.so}"
export PULSE_SERVER="${PULSE_SERVER:-127.0.0.1:4713}"
export MOZ_FAKE_NO_SANDBOX=1
export NODE_OPTIONS="${NODE_OPTIONS:---max-old-space-size=1536}"
export GALLIUM_DRIVER="${GALLIUM_DRIVER:-virpipe}"
export VTEST_SOCKET_NAME="${VTEST_SOCKET_NAME:-/tmp/.linuxpad-host/.virgl_test}"
export LANG="${LANG:-zh_CN.UTF-8}"
export LC_ALL="${LC_ALL:-zh_CN.UTF-8}"
export HOME="/home/dev"
export USER="dev"
export XDG_RUNTIME_DIR="/tmp/runtime-dev"

# PRoot 里 XDG_* 常为空，必须显式给出，否则 xfce 组件找不到 /etc/xdg 下的配置
export XDG_CONFIG_DIRS="/etc/xdg"
export XDG_DATA_DIRS="/usr/local/share:/usr/share"
export XDG_DATA_HOME="/home/dev/.local/share"
export XDG_CACHE_HOME="/home/dev/.cache"
export XDG_CONFIG_HOME="/home/dev/.config"

log() { echo "[desktop] $*"; }

# ---------- 系统级准备（需要 root）----------
mkdir -p /tmp/.ICE-unix /tmp/.X11-unix /home/dev/Workspace
chmod 1777 /tmp/.ICE-unix /tmp/.X11-unix 2>/dev/null || true

# XDG_RUNTIME_DIR 必须归 dev，否则 dbus 报
# "XDG_RUNTIME_DIR is owned by uid 0, not our uid 1000" 并拒绝起会话总线
rm -rf "${XDG_RUNTIME_DIR}"
mkdir -p "${XDG_RUNTIME_DIR}"
# root session: runtime dir stays root-owned (created above by root)
chmod 700 "${XDG_RUNTIME_DIR}"

rm -f /tmp/.X0-lock /tmp/.X99-lock 2>/dev/null || true

# dbus 需要 machine-id
if [ ! -s /etc/machine-id ]; then
  dbus-uuidgen > /etc/machine-id 2>/dev/null || true
fi

# 首次启动把系统级 xfconf 配置铺到 dev 家目录
XML_DIR=/home/dev/.config/xfce4/xfconf/xfce-perchannel-xml
mkdir -p "$XML_DIR"
if [ -z "$(ls -A "$XML_DIR" 2>/dev/null)" ]; then
  cp -a /etc/xdg/xfce4/xfconf/xfce-perchannel-xml/. "$XML_DIR"/ 2>/dev/null || true
fi
mkdir -p /home/dev/.local/share /home/dev/.cache
rm -f /home/dev/.config/chromium/Singleton* 2>/dev/null || true
chown -R dev:dev /home/dev/.config /home/dev/.local /home/dev/.cache \
                   /home/dev/Workspace 2>/dev/null || true

# ---------- 以 dev 身份拉起桌面 ----------
# 用独立脚本文件而不是 su -c "长字符串"，避免多层引号转义出错。
DEV_LAUNCHER=/tmp/.linuxpad-session.sh
cat > "$DEV_LAUNCHER" <<'EOS'
#!/bin/bash
set -uo pipefail
log() { echo "[desktop] $*"; }

# 日志与临时文件全部放进 dev 私有的 XDG_RUNTIME_DIR。
# 直接写 /tmp/xxx.log 会踩坑：/tmp 虽是 1777，但文件若已由 root 创建过，
# dev 身份再写就是 Permission denied，组件因此静默失败（xfconfd 表现为「退出」）。
RUN_DIR="${XDG_RUNTIME_DIR:-/tmp/runtime-dev}"
LOG_DIR="$RUN_DIR/logs"
mkdir -p "$LOG_DIR" 2>/dev/null || true

export DISPLAY="${DISPLAY:-:0}"
export LD_PRELOAD="${LD_PRELOAD:-/usr/local/lib/libx11_unix_fix.so}"

# xfconfd / panel 都要求 SESSION_MANAGER（ICE 会话管理器地址）。
# PRoot 下没有 session manager，给一个合成值让组件跳过「连接会话管理器」这一步；
# 缺少它时 panel 会打印 "Failed to connect to the session manager" 并放弃。
export SESSION_MANAGER="local/$(hostname):0.0"

eval "$(dbus-launch --sh-syntax)"
export DBUS_SESSION_BUS_ADDRESS DBUS_SESSION_BUS_PID
log "dbus 会话总线: $DBUS_SESSION_BUS_ADDRESS"

# xfconfd 必须先就绪：panel 启动瞬间就会连它，晚一步就 CRITICAL 退出
XFCONFD_BIN=$(ls /usr/lib/*/xfce4/xfconf/xfconfd 2>/dev/null | head -1)
if [ -n "$XFCONFD_BIN" ]; then
  "$XFCONFD_BIN" >"$LOG_DIR/xfconfd.log" 2>&1 &
  XFCONFD_PID=$!
  sleep 2
  if kill -0 "$XFCONFD_PID" 2>/dev/null; then
    log "xfconfd 就绪 (pid $XFCONFD_PID)"
  else
    log "警告: xfconfd 退出，详见 $LOG_DIR/xfconfd.log"
    XFCONFD_PID=""
  fi
else
  log "警告: 找不到 xfconfd"
  XFCONFD_PID=""
fi

xfwm4 --replace --sm-client-disable >"$LOG_DIR/xfwm4.log" 2>&1 &
XFWM4_PID=$!
sleep 2

xfce4-panel >"$LOG_DIR/panel.log" 2>&1 &
PANEL_PID=$!
sleep 1

xfsettingsd >"$LOG_DIR/xfsettingsd.log" 2>&1 &
XFSS_PID=$!

# 桌面背景由 xfdesktop 管理（它是根窗口的所有者，窗口关闭后会重绘背景）。
# 这一步很关键：只用 feh 画一次的话，没有进程负责重绘根窗口，
# 窗口关闭后旧像素会留在屏幕上，表现为「关不掉 / 留一点页面」。
XFDESKTOP_PID=""
if command -v xfdesktop >/dev/null 2>&1; then
  xfdesktop --disable-wm-check >"$LOG_DIR/xfdesktop.log" 2>&1 &
  XFDESKTOP_PID=$!
  sleep 1
  if kill -0 "$XFDESKTOP_PID" 2>/dev/null; then
    log "xfdesktop 就绪 (pid $XFDESKTOP_PID)"
  else
    log "警告: xfdesktop 退出，详见 $LOG_DIR/xfdesktop.log"
    XFDESKTOP_PID=""
  fi
else
  log "警告: 找不到 xfdesktop，退回 feh 静态铺图（会有残影风险）"
  if command -v feh >/dev/null 2>&1 && [ -f /usr/share/backgrounds/linuxpad-wallpaper.jpg ]; then
    feh --no-fehbg --bg-fill /usr/share/backgrounds/linuxpad-wallpaper.jpg >/dev/null 2>&1 &
  elif command -v xsetroot >/dev/null 2>&1; then
    xsetroot -solid "#162032" >/dev/null 2>&1 || true
  fi
fi

log "组件已启动: xfwm4=$XFWM4_PID panel=$PANEL_PID xfsettingsd=$XFSS_PID xfdesktop=${XFDESKTOP_PID:-none}"

cleanup() {
  for p in "$PANEL_PID" "$XFWM4_PID" "$XFSS_PID" ${XFDESKTOP_PID:-} ${XFCONFD_PID:-}; do
    kill -TERM "$p" 2>/dev/null || true
  done
  kill -TERM "${DBUS_SESSION_BUS_PID:-}" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

wait "$PANEL_PID"
EOS
chmod 755 "$DEV_LAUNCHER"
chown dev:dev "$DEV_LAUNCHER"

cd /home/dev
# 以当前身份 (PRoot 假 root) 启动桌面会话: PanVK/Zink 的 kopper 交换链只在
# guest uid=0 时能创建, dev (1000) 身份下 swapchain killed, 故不再 su dev。
# 宿主侧凭据不变 (仍是 app uid), 仅 guest 可见 uid 不同。
log "以 root 身份启动桌面"
exec "$DEV_LAUNCHER"
