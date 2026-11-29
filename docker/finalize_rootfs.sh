#!/usr/bin/env bash
# 提交阶段：注入 overlay、执行 Dockerfile 尾部配置，最后导出并压缩成 rootfs 镜像。
# 容器若被 WSL 回收会自动重启。
set -euo pipefail

DOCKER_DIR=/mnt/c/Users/liangyuan/Desktop/linuxpad/docker
OUT="$DOCKER_DIR/debian12-pad-rootfs.tar.zst"
LOG="$DOCKER_DIR/_finalize.log"

log() { echo "[finalize] $*" | tee -a "$LOG"; }

ensure_container() {
  if ! docker ps --format '{{.Names}}' | grep -qx lpbuild; then
    log "容器未运行，重启..."
    docker start lpbuild >/dev/null
    sleep 4
  fi
}

ensure_container

# 构建脚本放 /opt/.lpbuild，避免被清理阶段删掉后无法重跑
docker exec lpbuild mkdir -p /opt/.lpbuild

# ---------- 1. user 阶段 ----------
docker cp "$DOCKER_DIR/build_stage.sh" lpbuild:/opt/.lpbuild/build_stage.sh
docker exec lpbuild sh -c 'sed -i "s/\r$//" /opt/.lpbuild/build_stage.sh'
docker exec lpbuild sh /opt/.lpbuild/build_stage.sh user 2>&1 | tee -a "$LOG"

# ---------- 2. 注入 overlay ----------
log "注入 overlay 配置与脚本"
docker exec lpbuild rm -rf /tmp/ov
docker exec lpbuild mkdir -p /tmp/ov
docker cp "$DOCKER_DIR/overlay/." lpbuild:/tmp/ov/
docker exec lpbuild sh -c '
set -e
cp -a /tmp/ov/. /
chmod +x /usr/local/bin/start-desktop.sh \
         /usr/local/bin/chromium-pad \
         /usr/local/bin/run-agent-app \
         /usr/local/bin/panel-sysmon.sh
mkdir -p /home/dev/.config/xfce4/xfconf/xfce-perchannel-xml
cp -a /etc/xdg/xfce4/xfconf/xfce-perchannel-xml/. \
      /home/dev/.config/xfce4/xfconf/xfce-perchannel-xml/
chown -R dev:dev /home/dev
fc-cache -f >/dev/null 2>&1 || true
rm -rf /tmp/ov
' 2>&1 | tee -a "$LOG"

# ---------- 3. 清理镜像内构建残留 ----------
log "清理构建残留"
docker exec lpbuild sh -c '
set -e
apt-get clean
rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/* /root/.npm /root/.cache /opt/.lpbuild
rm -f /usr/local/bin/docker-apt-retry.sh
find / -xdev -name "*.deb" -delete 2>/dev/null || true
' 2>&1 | tee -a "$LOG"

# ---------- 4. 导出 ----------
log "导出容器文件系统"
docker export lpbuild -o "$DOCKER_DIR/debian12-pad-rootfs.tar"
TAR="$DOCKER_DIR/debian12-pad-rootfs.tar"
log "tar 体积: $(du -h "$TAR" | cut -f1)"

# ---------- 5. zstd 压缩 ----------
log "zstd -19 压缩中（较慢）..."
rm -f "$OUT"
zstd -T0 -19 --long=27 -f "$TAR" -o "$OUT"
SIZE=$(stat -c%s "$OUT")
log "镜像体积: $((SIZE / 1024 / 1024)) MB ($SIZE 字节)"

if [ "$SIZE" -gt 1073741824 ]; then
  log "警告: 超过 1GB 限制"
  exit 2
fi
rm -f "$TAR"
log "完成: $OUT"
