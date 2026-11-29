#!/usr/bin/env bash
# 在常驻构建容器 lpbuild 内执行一个构建阶段（base / xfce / browser / node / user）。
# 容器若被 WSL 回收会自动重启，已下载的 .deb 与 .done-* 标记都会保留，可断点续跑。
#
# 用法: bash docker/_stage.sh <phase>
set -euo pipefail

DOCKER_DIR=/mnt/c/Users/liangyuan/Desktop/linuxpad/docker
PHASE="${1:?用法: _stage.sh <base|xfce|browser|node|user>}"

if ! docker ps --format '{{.Names}}' | grep -qx lpbuild; then
  echo "[stage] 容器未运行，启动 lpbuild..."
  docker start lpbuild >/dev/null
  sleep 4
  # docker-clean 会在每次 dpkg 后删除 deb 缓存，破坏断点续传，务必移除
  docker exec lpbuild rm -f /etc/apt/apt.conf.d/docker-clean
fi

docker exec lpbuild mkdir -p /build
docker cp "$DOCKER_DIR/build_stage.sh" lpbuild:/build/build_stage.sh
docker exec lpbuild sh -c 'sed -i "s/\r$//" /build/build_stage.sh; chmod +x /build/build_stage.sh'

echo "=== 执行阶段: $PHASE ==="
docker exec lpbuild sh /build/build_stage.sh "$PHASE"
