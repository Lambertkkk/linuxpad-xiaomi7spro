#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IMAGE_NAME="linuxpad-debian12:arm64"
CONTAINER_NAME="linuxpad-export-tmp"
OUT_FILE="${SCRIPT_DIR}/debian12-pad-rootfs.tar.zst"
ZSTD_LEVEL="${ZSTD_LEVEL:-19}"

cleanup() {
  docker rm -f "${CONTAINER_NAME}" >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "[1/4] 检查前置工具 (docker / zstd)..."
command -v docker >/dev/null 2>&1 || { echo "错误: 未找到 docker"; exit 1; }
command -v zstd >/dev/null 2>&1 || { echo "错误: 未找到 zstd，请先安装 zstd"; exit 1; }

echo "[2/4] 构建 ARM64 Debian 12 黄金镜像 (${IMAGE_NAME})..."
# 说明: WSL2 / Docker Desktop 下默认 bridge 网络常无法访问外网 DNS，
# 这里强制使用 host 网络构建（仅影响构建阶段联网，不影响导出结果）。
docker build \
  --network host \
  --platform linux/arm64 \
  --progress plain \
  -t "${IMAGE_NAME}" "${SCRIPT_DIR}"

echo "[3/4] 创建临时容器并导出根文件系统..."
cleanup
docker create --platform linux/arm64 --name "${CONTAINER_NAME}" "${IMAGE_NAME}" >/dev/null

rm -f "${OUT_FILE}"
docker export "${CONTAINER_NAME}" | zstd -T0 "-${ZSTD_LEVEL}" -o "${OUT_FILE}"

echo "[4/4] 校验输出文件..."
SIZE_BYTES=$(stat -c%s "${OUT_FILE}")
SIZE_MB=$((SIZE_BYTES / 1024 / 1024))
echo "已生成: ${OUT_FILE} (${SIZE_MB} MB)"

if [ "${SIZE_BYTES}" -gt 1073741824 ]; then
  echo "警告: 压缩包超过 1GB 限制 (${SIZE_MB} MB)!" >&2
  exit 1
fi

echo "阶段一验收通过: ARM64 黄金镜像已就绪且体积 <= 1GB。"
