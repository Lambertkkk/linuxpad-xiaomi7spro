#!/system/bin/sh
set -e

# init_rootfs.sh <prefix_dir> <rootfs_dir> <archive_path>
PREFIX_DIR="$1"
ROOTFS_DIR="$2"
ARCHIVE_PATH="$3"

BIN_DIR="$PREFIX_DIR/bin"
LIB_DIR="$PREFIX_DIR/lib"
BUSYBOX="$BIN_DIR/busybox"
ZSTD="$BIN_DIR/zstd"
PROOT="$BIN_DIR/proot"

# Termux 二进制是 Android ELF（interpreter=/system/bin/linker64），
# 依赖库放在 prefix/lib，RUNPATH 已改写为 App 私有目录绝对路径；
# 再显式给一份 LD_LIBRARY_PATH 兜底（首次安装时目录可能刚创建）。
export LD_LIBRARY_PATH="$LIB_DIR${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export PROOT_LOADER="$PREFIX_DIR/libexec/proot/loader"
export PROOT_LOADER_32="$PREFIX_DIR/libexec/proot/loader32"
export PROOT_TMP_DIR="$(dirname "$ROOTFS_DIR")/tmp"
"$BUSYBOX" mkdir -p "$PROOT_TMP_DIR"

if [ ! -x "$BUSYBOX" ] || [ ! -x "$ZSTD" ] || [ ! -x "$PROOT" ]; then
  echo "ERROR: 缺少 busybox、zstd 或 proot: $BIN_DIR" >&2
  exit 1
fi
if [ ! -f "$ARCHIVE_PATH" ]; then
  echo "ERROR: 找不到镜像文件: $ARCHIVE_PATH" >&2
  exit 1
fi

echo "[LinuxPad] 校验运行时..."
"$BUSYBOX" true || { echo "ERROR: busybox 无法执行" >&2; exit 1; }
"$ZSTD" --version || { echo "ERROR: zstd 无法执行" >&2; exit 1; }

echo "[LinuxPad] 准备 rootfs 目录: $ROOTFS_DIR"
"$BUSYBOX" rm -rf "$ROOTFS_DIR"
"$BUSYBOX" mkdir -p "$ROOTFS_DIR"

echo "[LinuxPad] 解压镜像（zstd -d | proot --link2symlink tar -x）..."
# Android 免 Root 禁止普通 App 创建硬链接，通过 proot --link2symlink 自动转为软链接
"$ZSTD" -d -c "$ARCHIVE_PATH" | "$PROOT" --link2symlink "$BUSYBOX" tar -xf - -C "$ROOTFS_DIR"

if [ ! -x "$ROOTFS_DIR/bin/bash" ]; then
  echo "ERROR: 镜像缺少 /bin/bash，解压可能不完整" >&2
  exit 1
fi

echo "[LinuxPad] 配置挂载点与 DNS..."
"$BUSYBOX" mkdir -p "$ROOTFS_DIR/tmp" "$ROOTFS_DIR/dev/shm" \
                      "$ROOTFS_DIR/home/dev/Workspace" \
                      "$ROOTFS_DIR/home/dev/.config"
"$BUSYBOX" chmod 1777 "$ROOTFS_DIR/tmp" "$ROOTFS_DIR/dev/shm"

"$BUSYBOX" rm -f "$ROOTFS_DIR/etc/resolv.conf" "$ROOTFS_DIR/etc/hosts"
cat > "$ROOTFS_DIR/etc/resolv.conf" << 'EOF'
nameserver 223.5.5.5
nameserver 119.29.29.29
nameserver 8.8.8.8
EOF

# PRoot 下 /etc/hosts 常缺，补一份最小可用内容，避免 Java/Node 反查卡顿
cat > "$ROOTFS_DIR/etc/hosts" << 'EOF'
127.0.0.1 localhost linuxpad
::1       localhost ip6-localhost
EOF

echo "[LinuxPad] rootfs 初始化完成。"
