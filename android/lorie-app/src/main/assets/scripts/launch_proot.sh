#!/system/bin/sh
set -e

# launch_proot.sh <prefix_dir> <rootfs_dir> <tmp_dir> <gallium_driver>
PREFIX_DIR="$1"
ROOTFS_DIR="$2"
TMP_DIR="$3"
GALLIUM_DRIVER="${4:-zink}"

BIN_DIR="$PREFIX_DIR/bin"
LIB_DIR="$PREFIX_DIR/lib"
BUSYBOX="$BIN_DIR/busybox"
PROOT="$BIN_DIR/proot"

# Termux 二进制依赖 prefix/lib（RUNPATH 已改为绝对路径），再显式兜底一次
export LD_LIBRARY_PATH="$LIB_DIR${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"

# PRoot 的 loader 必须显式指定，否则会去 /data/data/com.termux/... 找
export PROOT_LOADER="$PREFIX_DIR/libexec/proot/loader"
export PROOT_LOADER_32="$PREFIX_DIR/libexec/proot/loader32"
export PROOT_TMP_DIR="$TMP_DIR"

# 必须开启 PRoot Seccomp-BPF 加速，严禁设置 PROOT_NO_SECCOMP=1
unset PROOT_NO_SECCOMP

CHILD_PID=""
cleanup() {
  if [ -n "$CHILD_PID" ]; then
    "$BUSYBOX" kill -TERM "$CHILD_PID" 2>/dev/null || true
    "$BUSYBOX" sleep 1
    "$BUSYBOX" kill -KILL "$CHILD_PID" 2>/dev/null || true
  fi
}
trap cleanup EXIT INT TERM HUP

"$BUSYBOX" mkdir -p "$TMP_DIR/.X11-unix" "$ROOTFS_DIR/tmp/.X11-unix" \
                    "$ROOTFS_DIR/dev/shm" /sdcard/Workspace 2>/dev/null || true

# 外部工作区：优先 /sdcard/Workspace，不可用时退回私有目录，避免 bind 失败直接崩溃
WORKSPACE_BIND=""
if [ -d /sdcard/Workspace ]; then
  WORKSPACE_BIND="-b /sdcard/Workspace:/home/dev/Workspace"
fi

# Debian 12 Mesa 22.3.6 硬编码连接 /tmp/.virgl_test，等待 VirGL socket 就绪并绑定进容器
VIRGL_BIND=""
if [ "$GALLIUM_DRIVER" = "virpipe" ]; then
  i=0
  while [ ! -S "$TMP_DIR/.virgl_test" ] && [ "$i" -lt 30 ]; do
    "$BUSYBOX" sleep 0.1
    i=$((i + 1))
  done
  if [ -S "$TMP_DIR/.virgl_test" ]; then
    VIRGL_BIND="-b $TMP_DIR/.virgl_test:/tmp/.virgl_test"
  fi
fi

TASKSET=""
if command -v taskset >/dev/null 2>&1 && taskset 3fc true >/dev/null 2>&1; then
  TASKSET="taskset 3fc"
fi

$TASKSET "$PROOT" \
  --link2symlink \
  -0 \
  -r "$ROOTFS_DIR" \
  -b /dev \
  -b /proc \
  -b /sys \
  -b "$ROOTFS_DIR/tmp:/dev/shm" \
  -b "$TMP_DIR:/tmp/.linuxpad-host" \
  -b "$TMP_DIR/.X11-unix:/tmp/.X11-unix" \
  $VIRGL_BIND \
  $WORKSPACE_BIND \
  -w /home/dev \
  /usr/bin/env -i \
    HOME=/home/dev \
    USER=dev \
    LOGNAME=dev \
    SHELL=/bin/bash \
    TERM=xterm-256color \
    PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    DISPLAY=:0 \
    LD_PRELOAD=/usr/lib/aarch64-linux-gnu/wlfixed_stub.so:/usr/local/lib/libx11_unix_fix.so \
    PULSE_SERVER=127.0.0.1:4713 \
    MOZ_FAKE_NO_SANDBOX=1 \
    GALLIUM_DRIVER="$GALLIUM_DRIVER" \
    MESA_LOADER_DRIVER_OVERRIDE=zink \
    VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/panfrost_kbase_icd.aarch64.json \
    VK_LOADER_LAYERS_DISABLE=VK_LAYER_MESA_device_select \
    PAN_I_WANT_A_BROKEN_VULKAN_DRIVER=1 \
    PANVK_KBASE_DEVICE=/dev/mali0 \
    PAN_KMOD_RESTRICT_TO_BACKENDS=kbase \
    PANVK_KBASE_WSI_NATIVE=1 \
    PANVK_KBASE_DRI3=raw \
    PAN_USE_KRAID=none \
    VTEST_SOCKET_NAME=/tmp/.linuxpad-host/.virgl_test \
    vblank_mode=0 \
    NODE_OPTIONS="--max-old-space-size=1536" \
    LANG=zh_CN.UTF-8 \
    LC_ALL=zh_CN.UTF-8 \
    TZ=Asia/Shanghai \
    /usr/local/bin/start-desktop.sh &

CHILD_PID=$!
wait "$CHILD_PID"
