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
         /usr/local/bin/panel-sysmon.sh \
         /usr/local/bin/vkapp
mkdir -p /home/dev/.config/xfce4/xfconf/xfce-perchannel-xml
cp -a /etc/xdg/xfce4/xfconf/xfce-perchannel-xml/. \
      /home/dev/.config/xfce4/xfconf/xfce-perchannel-xml/
chown -R dev:dev /home/dev
fc-cache -f >/dev/null 2>&1 || true
rm -rf /tmp/ov
' 2>&1 | tee -a "$LOG"

# ---------- 2.5. GPU 栈 (PanVK + trixie 库 + zink_dri) ----------
# 必须在瘦身之前：瘦身白名单已保留 zink_dri.so，见第 3 步。
log "安装 PanVK GPU 栈 (install-panvk.sh)"
docker cp "$DOCKER_DIR/install-panvk.sh" lpbuild:/opt/.lpbuild/install-panvk.sh
docker exec lpbuild sh -c 'sed -i "s/\r$//" /opt/.lpbuild/install-panvk.sh; chmod +x /opt/.lpbuild/install-panvk.sh'
docker exec lpbuild bash /opt/.lpbuild/install-panvk.sh 2>&1 | tee -a "$LOG"

# ---------- 3. 清理镜像内构建残留 ----------
log "清理构建残留"
docker exec lpbuild sh -c '
set -e
apt-get clean
rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/* /root/.npm /root/.cache /opt/.lpbuild
rm -f /usr/local/bin/docker-apt-retry.sh
find / -xdev -name "*.deb" -delete 2>/dev/null || true
# DRI 瘦身: 只保留 kms_swrast 本体 + swrast/virtio_gpu 两个链接名(与本体同 blob, 硬链接零占用;
# Mesa 按文件名注册驱动, GALLIUM_DRIVER=virpipe 必须能通过 virtio_gpu_dri.so 找到驱动)
# 另保留 zink_dri.so: 桌面默认走 Zink->PanVK, 删掉它 GALLIUM_DRIVER=zink 会找不到前端驱动。
DRI_DIR=/usr/lib/aarch64-linux-gnu/dri
find "$DRI_DIR" -maxdepth 1 -name "*_dri.so" ! -name "kms_swrast_dri.so" ! -name "swrast_dri.so" ! -name "virtio_gpu_dri.so" ! -name "zink_dri.so" -delete
ln -f "$DRI_DIR/kms_swrast_dri.so" "$DRI_DIR/virtio_gpu_dri.so"
ln -sf kms_swrast_dri.so "$DRI_DIR/swrast_dri.so"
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
