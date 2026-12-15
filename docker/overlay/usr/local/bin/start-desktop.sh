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
#
# 就绪方式：轮询探活 (最多约 10s) 取代固定 sleep；探活失败只警告继续。
# 看门狗：会话主循环每 2s 检查各组件存活，挂掉的组件自动重启
#   (panel/xfconfd 反复重启超过阈值视为会话不可恢复，退出让上层重启整链)。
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

# ---------- 拉起桌面会话 (以 guest root 身份，见文件尾注) ----------
DEV_LAUNCHER=/tmp/.linuxpad-session.sh
cat > "$DEV_LAUNCHER" <<'EOS'
#!/bin/bash
set -uo pipefail
log() { echo "[desktop] $*"; }

RUN_DIR="${XDG_RUNTIME_DIR:-/tmp/runtime-dev}"
LOG_DIR="$RUN_DIR/logs"
mkdir -p "$LOG_DIR" 2>/dev/null || true

export DISPLAY="${DISPLAY:-:0}"
export LD_PRELOAD="${LD_PRELOAD:-/usr/local/lib/libx11_unix_fix.so}"
export SESSION_MANAGER="local/$(hostname):0.0"

eval "$(dbus-launch --sh-syntax)"
export DBUS_SESSION_BUS_ADDRESS DBUS_SESSION_BUS_PID
log "dbus 会话总线: $DBUS_SESSION_BUS_ADDRESS"

# 轮询探活：每 0.2s 试一次，最多约 10 秒；失败只警告不中断启动
wait_ready() {
  local what="$1"; shift
  local tries=50
  while [ $tries -gt 0 ]; do
    "$@" >/dev/null 2>&1 && { log "$what 已就绪"; return 0; }
    tries=$((tries - 1))
    sleep 0.2
  done
  log "警告: $what 探活超时，继续启动 (看门狗会兜底重启)"
  return 1
}

XFCONFD_BIN=$(ls /usr/lib/*/xfce4/xfconf/xfconfd 2>/dev/null | head -1)
XFCONFD_PID=""; XFWM4_PID=""; PANEL_PID=""; XFSS_PID=""; XFDESKTOP_PID=""
XFDESKTOP_ENABLED=0
command -v xfdesktop >/dev/null 2>&1 && XFDESKTOP_ENABLED=1

start_xfconfd() {
  [ -n "$XFCONFD_BIN" ] || return 0
  "$XFCONFD_BIN" >"$LOG_DIR/xfconfd.log" 2>&1 &
  XFCONFD_PID=$!
}
start_xfwm4() {
  xfwm4 --replace --sm-client-disable >"$LOG_DIR/xfwm4.log" 2>&1 &
  XFWM4_PID=$!
}
start_panel() {
  xfce4-panel >"$LOG_DIR/panel.log" 2>&1 &
  PANEL_PID=$!
}
start_xfsettingsd() {
  xfsettingsd >"$LOG_DIR/xfsettingsd.log" 2>&1 &
  XFSS_PID=$!
}
start_xfdesktop() {
  [ "$XFDESKTOP_ENABLED" = 1 ] || return 0
  xfdesktop --disable-wm-check >"$LOG_DIR/xfdesktop.log" 2>&1 &
  XFDESKTOP_PID=$!
}

# xfconfd 必须先就绪：panel 启动瞬间就会连它，晚一步就 CRITICAL 退出
if [ -n "$XFCONFD_BIN" ]; then
  start_xfconfd
  wait_ready "xfconfd" xfconf-query -c xsettings -l
else
  log "警告: 找不到 xfconfd"
fi

start_xfwm4
wait_ready "xfwm4" pgrep -x xfwm4

start_panel
wait_ready "xfce4-panel" pgrep -x xfce4-panel

start_xfsettingsd

if [ "$XFDESKTOP_ENABLED" = 1 ]; then
  start_xfdesktop
  wait_ready "xfdesktop" pgrep -x xfdesktop
else
  log "xfdesktop 不可用，退回 feh 静态铺图（会有残影风险）"
  if command -v feh >/dev/null 2>&1 && [ -f /usr/share/backgrounds/linuxpad-wallpaper.jpg ]; then
    feh --no-fehbg --bg-fill /usr/share/backgrounds/linuxpad-wallpaper.jpg >/dev/null 2>&1 &
  elif command -v xsetroot >/dev/null 2>&1; then
    xsetroot -solid "#162032" >/dev/null 2>&1 || true
  fi
fi

log "组件已启动: xfconfd=$XFCONFD_PID xfwm4=$XFWM4_PID panel=$PANEL_PID xfsettingsd=$XFSS_PID xfdesktop=${XFDESKTOP_PID:-none}"

cleanup() {
  for p in "$PANEL_PID" "$XFWM4_PID" "$XFSS_PID" ${XFDESKTOP_PID:-} ${XFCONFD_PID:-}; do
    [ -n "$p" ] && kill -TERM "$p" 2>/dev/null || true
  done
  kill -TERM "${DBUS_SESSION_BUS_PID:-}" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

# ---------- 看门狗主循环 ----------
declare -A RESTARTS=( [xfconfd]=0 [xfwm4]=0 [panel]=0 [xfsettingsd]=0 [xfdesktop]=0 )
check_component() {
  local name="$1" pid="$2"
  if [ -z "$pid" ] || ! kill -0 "$pid" 2>/dev/null; then
    RESTARTS[$name]=$(( ${RESTARTS[$name]} + 1 ))
    local n=${RESTARTS[$name]}
    if [ $n -gt 10 ] && { [ "$name" = panel ] || [ "$name" = xfconfd ]; }; then
      log "致命: $name 反复重启超过阈值，结束会话由上层重启整链"
      exit 1
    fi
    log "$name 已退出，2 秒后重启 (第 $n 次)"
    sleep 2
    case "$name" in
      xfconfd) start_xfconfd ;;
      xfwm4) start_xfwm4 ;;
      panel) start_panel ;;
      xfsettingsd) start_xfsettingsd ;;
      xfdesktop) start_xfdesktop ;;
    esac
  fi
}

while true; do
  sleep 2
  if [ -n "${DBUS_SESSION_BUS_PID:-}" ] && ! kill -0 "$DBUS_SESSION_BUS_PID" 2>/dev/null; then
    log "dbus 会话总线已退出，结束会话"
    exit 1
  fi
  [ -n "$XFCONFD_BIN" ] && check_component xfconfd "$XFCONFD_PID"
  check_component xfwm4 "$XFWM4_PID"
  check_component panel "$PANEL_PID"
  check_component xfsettingsd "$XFSS_PID"
  [ "$XFDESKTOP_ENABLED" = 1 ] && check_component xfdesktop "$XFDESKTOP_PID"
done
EOS
chmod 755 "$DEV_LAUNCHER"
chown dev:dev "$DEV_LAUNCHER"

cd /home/dev
# 以当前身份 (PRoot 假 root) 启动桌面会话: PanVK/Zink 的 kopper 交换链只在
# guest uid=0 时能创建, dev (1000) 身份下 swapchain killed, 故不再 su dev。
# 宿主侧凭据不变 (仍是 app uid), 仅 guest 可见 uid 不同。
log "以 root 身份启动桌面"
exec "$DEV_LAUNCHER"
