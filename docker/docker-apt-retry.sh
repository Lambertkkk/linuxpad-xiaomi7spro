#!/bin/sh
# 构建期 apt 包装：国内镜像自动切换 + 分段重试 + 断点续传。
#
# 设计要点：
#   1. 把 "更新索引" 与 "下载 .deb" 与 "安装" 三个阶段拆开：
#      - 索引成功后就固定用该镜像下载，不再因为下载抖动而白白浪费一轮 update。
#      - apt 会把已下载成功的 .deb 留在 /var/cache/apt/archives，重试天然增量。
#   2. 单次连接超时压到 20s（国内网络偶发 TCP 黑洞，长超时只会死等）。
#   3. 最后 --no-download 安装，此时纯本地操作，失败多半是依赖冲突，直接报错。
#
# 用法: docker-apt-retry.sh <pkg> [pkg...]
set -u

SOURCES=/etc/apt/sources.list.d/debian.sources
MIRRORS="http://mirrors.aliyun.com http://mirrors.tuna.tsinghua.edu.cn http://mirrors.ustc.edu.cn http://deb.debian.org"
CACHE=/var/cache/apt/archives

APT_OPTS="-o Acquire::Retries=3 -o Acquire::http::Timeout=20 -o Acquire::https::Timeout=20 \
-o Acquire::http::Pipeline-Depth=0 -o Acquire::Queue-Mode=access \
-o Acquire::http::No-Cache=true -o Dpkg::Use-Pty=0"

set_mirror() {
  base="$1"
  [ -f "$SOURCES" ] || return 0
  sed -i -E "s#^(URIs: ).*/debian\$#\1${base}/debian#" "$SOURCES"
  sed -i -E "s#^(URIs: ).*/debian-security\$#\1${base}/debian-security#" "$SOURCES"
}

cached_count() { ls "$CACHE"/*.deb 2>/dev/null | wc -l; }

# ---------- 阶段 1：找到能用的索引源 ----------
GOOD=""
for round in 1 2 3 4 5 6; do
  for base in $MIRRORS; do
    echo "[apt-retry] update round=${round} mirror=${base}"
    set_mirror "$base"
    # shellcheck disable=SC2086
    if apt-get $APT_OPTS update >/tmp/apt-update.log 2>&1; then
      echo "[apt-retry] 索引就绪: ${base}"
      GOOD="$base"
      break 2
    fi
    tail -n 2 /tmp/apt-update.log 2>/dev/null | sed 's/^/    /'
  done
done
[ -n "$GOOD" ] || { echo "[apt-retry] 所有镜像源索引均失败" >&2; exit 1; }

# ---------- 阶段 2：下载（同一镜像内多次重试，缓存增量累积） ----------
for round in 1 2 3 4 5 6 7 8; do
  before=$(cached_count)
  echo "[apt-retry] download round=${round} cached=${before}"
  # shellcheck disable=SC2086
  apt-get $APT_OPTS install -y --no-install-recommends --download-only "$@" >/tmp/apt-dl.log 2>&1 && break
  after=$(cached_count)
  echo "[apt-retry] 本轮新增 ${after} -> ${after} 个包 (from ${before})"
  if [ "$after" = "$before" ] && [ "$round" -ge 3 ]; then
    # 连续 3 轮没有进展，换镜像
    echo "[apt-retry] 无进展，切换镜像"
    for base in $MIRRORS; do
      [ "$base" = "$GOOD" ] && continue
      set_mirror "$base"
      # shellcheck disable=SC2086
      if apt-get $APT_OPTS update >/tmp/apt-update.log 2>&1; then GOOD="$base"; echo "[apt-retry] 新镜像: ${base}"; break; fi
    done
  fi
  tail -n 2 /tmp/apt-dl.log 2>/dev/null | sed 's/^/    /'
done

# ---------- 阶段 3：离线安装 ----------
# shellcheck disable=SC2086
if apt-get $APT_OPTS install -y --no-install-recommends --no-download "$@" >/tmp/apt-install.log 2>&1; then
  echo "[apt-retry] OK via ${GOOD} (cached=$(cached_count))"
  rm -f /tmp/apt-*.log
  exit 0
fi

echo "[apt-retry] 安装失败，尾部日志:" >&2
tail -n 20 /tmp/apt-install.log >&2
exit 1
