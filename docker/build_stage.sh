#!/bin/sh
# 容器内构建驱动：分阶段、可重复执行（幂等）。每一步失败都可以原地重跑，
# 已下载的 .deb 保留在 /var/cache/apt/archives，不会像 docker build 那样整层重来。
set -u

MIRRORS="http://mirrors.aliyun.com http://mirrors.tuna.tsinghua.edu.cn http://mirrors.ustc.edu.cn http://deb.debian.org"
SOURCES=/etc/apt/sources.list.d/debian.sources
CACHE=/var/cache/apt/archives
LOG=/tmp/lpbuild.log
mkdir -p /tmp

APT_OPTS="-o Acquire::Retries=3 -o Acquire::http::Timeout=25 -o Acquire::https::Timeout=25 \
-o Acquire::http::Pipeline-Depth=0 -o Acquire::Queue-Mode=access \
-o Acquire::http::No-Cache=true -o Dpkg::Use-Pty=0"

log() { echo "[build] $*" | tee -a "$LOG"; }

set_mirror() {
  sed -i -E "s#^(URIs: ).*/debian\$#\1$1/debian#" "$SOURCES"
  sed -i -E "s#^(URIs: ).*/debian-security\$#\1$1/debian-security#" "$SOURCES"
}

cached_count() { ls "$CACHE"/*.deb 2>/dev/null | wc -l; }

# apt_install <phase-name> <pkg...>
apt_install() {
  phase="$1"; shift
  if [ -f "/tmp/.done-$phase" ]; then log "跳过已完成阶段: $phase"; return 0; fi

  # apt-get update 在「部分索引下载失败」时仍返回 0，导致后续 install 全部
  # "Unable to locate package"。这里改为直接验证「索引里能否解析出我们真正要装的包」，
  # 这比检查 /var/lib/apt/lists 下文件大小可靠得多（apt 会压成 .lz4/.xz，还可能在 partial/）。
  index_ok() {
    for probe in "$@"; do
      apt-cache show "$probe" >/dev/null 2>&1 && return 0
    done
    return 1
  }

  GOOD=""
  for round in 1 2 3 4 5 6 7 8; do
    for base in $MIRRORS; do
      log "$phase: update round=$round mirror=$base"
      set_mirror "$base"
      # shellcheck disable=SC2086
      apt-get $APT_OPTS update >>"$LOG" 2>&1
      if index_ok "$@"; then GOOD="$base"; break 2; fi
      log "$phase: 该源解析不出所需包，换源"
      tail -n 2 "$LOG" | sed 's/^/    /'
    done
  done
  if [ -z "$GOOD" ]; then log "$phase: 所有镜像索引失败"; return 1; fi
  log "$phase: 索引就绪 $GOOD"

  for round in 1 2 3 4 5 6 7 8 9 10; do
    before=$(cached_count)
    log "$phase: download round=$round cached=$before"
    # shellcheck disable=SC2086
    if apt-get $APT_OPTS install -y --no-install-recommends --download-only "$@" >>"$LOG" 2>&1; then
      break
    fi
    after=$(cached_count)
    log "$phase: 新增 $((after - before)) 个包，累计 $after"
    if [ "$after" = "$before" ] && [ "$round" -ge 2 ]; then
      log "$phase: 无进展，换镜像"
      for base in $MIRRORS; do
        [ "$base" = "$GOOD" ] && continue
        set_mirror "$base"
        # shellcheck disable=SC2086
        apt-get $APT_OPTS update >>"$LOG" 2>&1
        if index_ok; then GOOD="$base"; log "$phase: 新镜像 $base"; break; fi
      done
    fi
    tail -n 2 "$LOG" | sed 's/^/    /'
  done

  # shellcheck disable=SC2086
  if apt-get $APT_OPTS install -y --no-install-recommends --no-download "$@" >>"$LOG" 2>&1; then
    touch "/tmp/.done-$phase"
    log "$phase: 完成 (cached=$(cached_count))"
    return 0
  fi
  log "$phase: 安装失败"
  tail -n 20 "$LOG" | sed 's/^/    /'
  return 1
}

export DEBIAN_FRONTEND=noninteractive

case "${1:-all}" in
  base)
    apt_install base ca-certificates curl locales tzdata sudo procps || exit 1
    sed -i 's/^# *zh_CN.UTF-8 UTF-8/zh_CN.UTF-8 UTF-8/' /etc/locale.gen
    sed -i 's/^# *en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen
    locale-gen >>"$LOG" 2>&1
    ln -snf /usr/share/zoneinfo/Asia/Shanghai /etc/localtime
    echo "Asia/Shanghai" > /etc/timezone
    log "base: locale/tz 完成"
    ;;
  xfce)
    apt_install xfce \
      dbus-x11 xfce4-session xfwm4 xfce4-panel xfce4-terminal xfce4-genmon-plugin \
      thunar xdg-utils adwaita-icon-theme arc-theme papirus-icon-theme \
      fonts-noto-cjk fonts-jetbrains-mono fontconfig \
      libgl1-mesa-dri libglx-mesa0 libegl-mesa0 mesa-utils libpulse0 pulseaudio-utils || exit 1
    ;;
  browser)
    apt_install browser \
      chromium git wget unzip build-essential ripgrep fd-find tmux openssh-client \
      python3 python3-pip python3-venv \
      libnss3 libatk1.0-0 libatk-bridge2.0-0 libcups2 libdrm2 libxkbcommon0 \
      libxcomposite1 libxdamage1 libxfixes3 libxrandr2 libgbm1 libasound2 \
      libgtk-3-0 libxshmfence1 || exit 1
    ;;
  node)
    if [ -f /tmp/.done-node ]; then log "跳过已完成阶段: node"; exit 0; fi
    ARCH="$(dpkg --print-architecture)"
    case "$ARCH" in arm64) NODE_ARCH=arm64 ;; amd64) NODE_ARCH=x64 ;; *) exit 1 ;; esac
    ok=0
    for base in "https://mirrors.aliyun.com/nodejs-release" \
                "https://registry.npmmirror.com/-/binary/node" \
                "https://nodejs.org/dist"; do
      for try in 1 2 3; do
        if curl -fsSL --retry 5 --retry-delay 3 --connect-timeout 20 -m 900 \
             -o /tmp/node.tar.xz "${base}/v22.11.0/node-v22.11.0-linux-${NODE_ARCH}.tar.xz" 2>>"$LOG"; then
          ok=1; break 2
        fi
        log "node: 下载失败 $base (try $try)"
        sleep 5
      done
    done
    [ "$ok" = "1" ] || { log "node: 全部源失败"; exit 1; }
    tar -xJf /tmp/node.tar.xz -C /usr/local --strip-components=1 \
        --exclude='*/CHANGELOG.md' --exclude='*/LICENSE' --exclude='*/README.md' 2>>"$LOG"
    rm -f /tmp/node.tar.xz
    /usr/local/bin/node -v | tee -a "$LOG"
    /usr/local/bin/npm config set registry https://registry.npmmirror.com
    /usr/local/bin/npm install -g pnpm@9 >>"$LOG" 2>&1 || { log "pnpm 安装失败"; exit 1; }
    /usr/local/bin/npm cache clean --force >>"$LOG" 2>&1
    /usr/local/bin/pnpm --version | tee -a "$LOG"
    touch /tmp/.done-node
    ;;
  user)
    if ! id dev >/dev/null 2>&1; then
      useradd -m -s /bin/bash -G sudo dev
      echo "dev ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/dev
      chmod 0440 /etc/sudoers.d/dev
    fi
    mkdir -p /home/dev/Workspace /home/dev/.config/xfce4/xfconf/xfce-perchannel-xml
    chown -R dev:dev /home/dev
    log "user: dev 就绪"
    ;;
  *)
    log "未知阶段: $1"; exit 1 ;;
esac
log "阶段 $1 结束"
