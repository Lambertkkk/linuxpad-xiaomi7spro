#!/usr/bin/env bash
# 在构建容器 (lpbuild, Debian 12 arm64) 内安装 PanVK GPU 栈，幂等可重跑。
# 内容与设备上已验证的 surgical 安装一致 (见 docs/panvk-direct-vulkan.md):
#   zenithblue PanVK .so + ICD / libSPIRV-Tools.so / wlfixed_stub /
#   trixie glibc 等库就位替换 (bookworm 原件备份到 /home/dev/glibc-backup-2.36) /
#   zink_dri.so 兜底恢复。
# 在 finalize_rootfs.sh 的 overlay 注入之后、瘦身之前执行。
set -euo pipefail

log() { echo "[install-panvk] $*"; }

PANVK_TAG="panvk-kbase-v26.3.1"
PANVK_URL="https://github.com/zenithblue-oss/panvk-kbase-android/releases/download/${PANVK_TAG}/libvulkan_panfrost-glibc-aarch64.so"
PANVK_SHA256="063bcf0cacd6605458f01530e7fc4f4de43cda7d7a995d9518e1a6e38f5d0db6"
LIBDIR=/usr/lib/aarch64-linux-gnu
TRIXIE_ROOT=/opt/trixie-libs/root
DEB_MIRROR="${DEB_MIRROR:-http://deb.debian.org/debian}"

# ---------- 1. PanVK 驱动本体 + ICD ----------
if [ -f "$LIBDIR/libvulkan_panfrost.so" ]; then
  log "libvulkan_panfrost.so 已存在，跳过下载"
else
  log "下载 PanVK ${PANVK_TAG} ..."
  curl -fL --retry 3 -o /tmp/libvulkan_panfrost-glibc-aarch64.so "$PANVK_URL"
  echo "${PANVK_SHA256}  /tmp/libvulkan_panfrost-glibc-aarch64.so" | sha256sum -c -
  install -m 0755 /tmp/libvulkan_panfrost-glibc-aarch64.so "$LIBDIR/libvulkan_panfrost.so"
  rm -f /tmp/libvulkan_panfrost-glibc-aarch64.so
fi

mkdir -p /usr/share/vulkan/icd.d
cat > /usr/share/vulkan/icd.d/panfrost_kbase_icd.aarch64.json <<'JSON'
{
    "ICD": {
        "api_version": "1.4.363",
        "library_arch": "64",
        "library_path": "/usr/lib/aarch64-linux-gnu/libvulkan_panfrost.so"
    },
    "file_format_version": "1.0.1"
}
JSON
log "ICD 已写入"

# ---------- 2. trixie 库下载到 /opt/trixie-libs/root ----------
mkdir -p "$TRIXIE_ROOT" /tmp/panvk-debs
if [ ! -e "$TRIXIE_ROOT/usr/lib/aarch64-linux-gnu/libc.so.6" ]; then
  log "添加临时 trixie 源并下载库 deb ..."
  echo "deb ${DEB_MIRROR} trixie main" > /etc/apt/sources.list.d/trixie.list
  apt-get update -qq
  (
    cd /tmp/panvk-debs
    apt-get download libc6/trixie libstdc++6/trixie libwayland-client0/trixie libdisplay-info2/trixie
    # libSPIRV-Tools: trixie 包名各版本不同，依次尝试 (失败不退出，后面走源码构建兜底)
    apt-get download libspirv-tools1v5/trixie \
      || apt-get download libspirv-tools/trixie \
      || log "警告: libSPIRV-Tools deb 不可用，将在第 3 步源码构建"
  )
  rm -f /etc/apt/sources.list.d/trixie.list
  apt-get update -qq || true
  for deb in /tmp/panvk-debs/*.deb; do
    [ -e "$deb" ] || continue
    dpkg-deb -x "$deb" "$TRIXIE_ROOT"
    log "解包 $(basename "$deb")"
  done
  rm -rf /tmp/panvk-debs
else
  log "trixie 库已解包，跳过下载"
fi

# ---------- 3. libSPIRV-Tools.so (DT_NEEDED 精确文件名) ----------
if [ ! -e "$LIBDIR/libSPIRV-Tools.so" ]; then
  CAND=$(ls "$TRIXIE_ROOT"/usr/lib/aarch64-linux-gnu/libSPIRV-Tools.so.* 2>/dev/null | head -1 || true)
  if [ -n "$CAND" ]; then
    log "从 trixie deb 安装 libSPIRV-Tools.so (源文件 $CAND)"
    install -m 0755 "$CAND" "$LIBDIR/libSPIRV-Tools.so"
  else
    log "源码构建 libSPIRV-Tools (SPIRV-Tools v2025.1) ..."
    EXTRA_PKGS=""
    for p in cmake ninja-build git g++; do
      command -v "${p/g++/g++}" >/dev/null 2>&1 || EXTRA_PKGS="$EXTRA_PKGS $p"
    done
    [ -n "$EXTRA_PKGS" ] && apt-get install -y --no-install-recommends $EXTRA_PKGS
    rm -rf /tmp/spirv-build && mkdir -p /tmp/spirv-build
    git clone --depth 1 --branch v2025.1 https://github.com/KhronosGroup/SPIRV-Tools.git /tmp/spirv-build/tools
    git clone --depth 1 --branch vulkan-sdk-1.4.309.0 https://github.com/KhronosGroup/SPIRV-Headers.git /tmp/spirv-build/tools/external/spirv-headers
    cmake -S /tmp/spirv-build/tools -B /tmp/spirv-build/build -GNinja \
      -DSPIRV_SKIP_EXECUTABLES=ON -DBUILD_SHARED_LIBS=ON -DCMAKE_BUILD_TYPE=Release >/dev/null
    ninja -C /tmp/spirv-build/build SPIRV-Tools-shared
    install -m 0755 /tmp/spirv-build/build/source/libSPIRV-Tools-shared.so "$LIBDIR/libSPIRV-Tools.so"
    rm -rf /tmp/spirv-build
    # 构建依赖不进最终镜像 (仅当本次新装时)
    [ -n "$EXTRA_PKGS" ] && apt-get purge -y $EXTRA_PKGS >/dev/null 2>&1 || true
  fi
fi

# ---------- 4. wl_fixes 桩 (源码在 overlay /usr/local/src) ----------
if [ ! -e "$LIBDIR/wlfixed_stub.so" ]; then
  command -v gcc >/dev/null 2>&1 || apt-get install -y --no-install-recommends gcc libc6-dev
  gcc -shared -fPIC -O2 -o "$LIBDIR/wlfixed_stub.so" /usr/local/src/wlfixed_stub.c
  log "wlfixed_stub.so 已编译 (无 SONAME，与设备验证版本一致)"
fi

# ---------- 5. zink_dri.so 兜底 (瘦身误删时从 bookworm deb 恢复) ----------
DRI_DIR="$LIBDIR/dri"
if [ ! -e "$DRI_DIR/zink_dri.so" ]; then
  log "zink_dri.so 缺失，从 libgl1-mesa-dri 恢复 ..."
  mkdir -p /tmp/mesa-deb && cd /tmp/mesa-deb
  apt-get download libgl1-mesa-dri
  dpkg-deb -x libgl1-mesa-dri*.deb /tmp/mesa-deb/x
  install -m 0644 /tmp/mesa-deb/x/usr/lib/aarch64-linux-gnu/dri/zink_dri.so "$DRI_DIR/zink_dri.so"
  cd / && rm -rf /tmp/mesa-deb
fi

# ---------- 6. trixie 库就位替换 (原件备份) ----------
BK=/home/dev/glibc-backup-2.36
mkdir -p "$BK"
swap_lib() {
  local soname="$1"
  local srcdir="$TRIXIE_ROOT/usr/lib/aarch64-linux-gnu"
  local src=""
  if [ -f "$srcdir/$soname" ] && [ ! -L "$srcdir/$soname" ]; then
    src="$srcdir/$soname"
  else
    src=$(ls "$srcdir"/${soname}.* 2>/dev/null | sort -V | tail -1 || true)
  fi
  [ -n "$src" ] && [ -e "$src" ] || { log "跳过 $soname (trixie 包中无此文件)"; return 0; }
  local verfile
  verfile=$(basename "$src")
  # 备份当前的版本文件 (仅首次)
  for f in "$LIBDIR"/${soname}*; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    local bn
    bn=$(basename "$f")
    [ -e "$BK/${bn}.bak236" ] || cp -aL "$f" "$BK/${bn}.bak236" 2>/dev/null || true
  done
  install -m 0755 "$src" "$LIBDIR/$verfile"
  ln -sf "$verfile" "$LIBDIR/$soname"
  log "已替换 $soname -> $verfile"
}
for soname in ld-linux-aarch64.so.1 libc.so.6 libm.so.6 libutil.so.1 \
              libpthread.so.0 libdl.so.2 librt.so.1 \
              libnss_files.so.2 libnss_dns.so.2 libnss_compat.so.2 \
              libstdc++.so.6 libwayland-client.so.0 libdisplay-info.so.2; do
  swap_lib "$soname"
done

# 刷新 ld.so 缓存：SONAME 索引必须指向新版本文件，否则加载器会按旧缓存
# 找到 bookworm 的旧版本 (设备上验证过，跳过这步 PanVK 会缺符号失败)。
ldconfig || true

log "完成。校验: PanVK=$(test -e "$LIBDIR/libvulkan_panfrost.so" && echo OK) SPIRV=$(test -e "$LIBDIR/libSPIRV-Tools.so" && echo OK) stub=$(test -e "$LIBDIR/wlfixed_stub.so" && echo OK) zink_dri=$(test -e "$DRI_DIR/zink_dri.so" && echo OK) libc=$(strings "$LIBDIR/libc.so.6" 2>/dev/null | grep -m1 -oE 'GLIBC_2\.[0-9]+' | tail -1)"
