#!/usr/bin/env bash
# 从 Termux 官方 aarch64 仓库抓取 LinuxPad 所需的原生运行时（proot / busybox / zstd /
# virgl_test_server_android / pulseaudio 及其依赖库、PulseAudio 模块、VirGL 库），
# 组装成一个自包含的 prefix 目录并落到 android/lorie-app/src/main/assets/bootstrap/。
#
# 关键处理：
#   1. Termux 二进制把 /data/data/com.termux/files/usr 写死进 RUNPATH 与默认配置路径，
#      这里用 patchelf 把 RUNPATH 改写为 $ORIGIN 相对路径，使其可运行在 App 私有目录。
#   2. 只保留 NEEDED 传递闭包内的共享库，避免 250+ 个无关库把 APK 撑大。
#   3. 一并带上 proot 的 loader/loader32（PROOT_LOADER 需要）。
#
# 用法（WSL / Linux 主机，需要 curl / ar / tar / readelf / patchelf）：
#   bash android/tools/fetch_bootstrap.sh
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
OUT_DIR="${PROJECT_DIR}/android/lorie-app/src/main/assets/bootstrap"
PREFIX="${OUT_DIR}/prefix"
WORK="${WORK:-/tmp/linuxpad-bootstrap}"

MIRRORS=(
  "https://mirrors.aliyun.com/termux/termux-main"
  "https://packages-cf.termux.dev/apt/termux-main"
  "https://mirrors.tuna.tsinghua.edu.cn/termux/apt/termux-main"
)

for tool in curl ar tar readelf patchelf; do
  command -v "$tool" >/dev/null 2>&1 || { echo "错误: 缺少工具 $tool" >&2; exit 1; }
done

rm -rf "$PREFIX"
# 同时清掉旧布局（顶层 bin/ 与 lib/），否则会和新 prefix/ 结构混在一起，
# 且其中的符号链接会让 Gradle 的 assets 快照直接失败。
rm -rf "${OUT_DIR}"/busybox "${OUT_DIR}"/proot "${OUT_DIR}"/zstd \
       "${OUT_DIR}"/pulseaudio "${OUT_DIR}"/virgl_test_server_android \
       "${OUT_DIR}"/lib
mkdir -p "$PREFIX"/{bin,lib,libexec/proot,etc/pulse} \
         "$PREFIX/lib/pulseaudio/modules" \
         "$PREFIX/opt/virglrenderer-android/lib" \
         "$WORK"
cd "$WORK"

fetch_index() {
  for m in "${MIRRORS[@]}"; do
    for try in 1 2 3; do
      echo "[*] 获取索引: ${m} (try ${try})" >&2
      if curl -sSL --retry 3 --connect-timeout 20 -m 240 -o Packages.tmp \
           "${m}/dists/stable/main/binary-aarch64/Packages" && [ -s Packages.tmp ]; then
        mv Packages.tmp Packages
        echo "$m"
        return 0
      fi
      sleep 3
    done
  done
  return 1
}

BASE="$(fetch_index)" || { echo "错误: 无法获取 Termux Packages 索引" >&2; exit 1; }
echo "[+] 使用镜像: ${BASE}"

field() { # field <pkg> <field-name>
  awk -v p="$1" -v key="$2:" 'BEGIN{RS="";FS="\n"}
    { n=""; v="";
      for(i=1;i<=NF;i++){
        if($i ~ "^Package: ") n=substr($i,10);
        if(index($i, key" ") == 1) v=substr($i, length(key)+2);
      }
      if(n==p) print v }' Packages
}

ROOT_PKGS=(proot busybox zstd virglrenderer-android pulseaudio)

# ---------- 依赖闭包（用于下载 deb） ----------
declare -A WANT=()
queue=("${ROOT_PKGS[@]}")
while [ ${#queue[@]} -gt 0 ]; do
  pkg="${queue[0]}"; queue=("${queue[@]:1}")
  [ -n "${WANT[$pkg]:-}" ] && continue
  WANT[$pkg]=1
  deps="$(field "$pkg" Depends)"
  IFS=',' read -ra arr <<< "$deps"
  for d in "${arr[@]}"; do
    d=$(echo "$d" | sed -e 's/([^)]*)//g' -e 's/|.*//' -e 's/^ *//' -e 's/ *$//')
    [ -z "$d" ] && continue
    [ -n "${WANT[$d]:-}" ] && continue
    queue+=("$d")
  done
done
echo "[*] 需要下载 ${#WANT[@]} 个 deb 包"

# ---------- 下载并解包到 WORK/root ----------
mkdir -p "${WORK}/debs" "${WORK}/root"
FAILED=()
for pkg in "${!WANT[@]}"; do
  fn="$(field "$pkg" Filename)"
  if [ -z "$fn" ]; then echo "[!] 索引中缺少包: $pkg" >&2; FAILED+=("$pkg"); continue; fi
  deb="${WORK}/debs/$(basename "$fn")"
  if [ ! -s "$deb" ]; then
    ok=0
    for m in "$BASE" "${MIRRORS[@]}"; do
      for try in 1 2 3; do
        if curl -sSL --retry 3 --connect-timeout 20 -m 420 -o "$deb" "${m}/${fn}" && [ -s "$deb" ]; then
          ok=1; break 2
        fi
        sleep 2
      done
    done
    [ "$ok" = "1" ] || { echo "[!] 下载失败: $pkg" >&2; FAILED+=("$pkg"); rm -f "$deb"; continue; }
  fi
  ( cd "${WORK}/debs" && ar x "$deb" 2>/dev/null ) || { echo "[!] 解包失败: $pkg" >&2; continue; }
  data=$(ls "${WORK}/debs"/data.tar.* 2>/dev/null | head -1)
  [ -z "$data" ] && { echo "[!] 无 data.tar: $pkg" >&2; continue; }
  tar -xf "$data" -C "${WORK}/root"
  rm -f "${WORK}/debs"/data.tar.* "${WORK}/debs"/control.tar.* "${WORK}/debs"/debian-binary
done

TROOT="${WORK}/root/data/data/com.termux/files/usr"
[ -d "$TROOT" ] || { echo "错误: Termux 载荷目录缺失" >&2; exit 1; }

# ---------- 复制二进制 ----------
echo "[*] 安装二进制..."
for b in proot busybox zstd virgl_test_server_android pulseaudio pacat pactl; do
  if [ -f "${TROOT}/bin/$b" ]; then
    install -m 0755 "${TROOT}/bin/$b" "${PREFIX}/bin/$b"
    echo "    + bin/$b"
  fi
done
for l in loader loader32; do
  [ -f "${TROOT}/libexec/proot/$l" ] && install -m 0755 "${TROOT}/libexec/proot/$l" "${PREFIX}/libexec/proot/$l" && echo "    + libexec/proot/$l"
done

# ---------- VirGL 与 ANGLE 库 ----------
if [ -d "${TROOT}/opt/virglrenderer-android/lib" ]; then
  cp -a "${TROOT}/opt/virglrenderer-android/lib/." "${PREFIX}/opt/virglrenderer-android/lib/"
fi
if [ -d "${TROOT}/opt/virglrenderer-android/libexec" ]; then
  cp -a "${TROOT}/opt/virglrenderer-android/libexec" "${PREFIX}/opt/virglrenderer-android/"
fi
# ANGLE 仅在 --angle-* 模式使用；这里保留 gl 后端以便软/硬回退（体积约 6MB）
if [ -d "${TROOT}/opt/angle-android/gl" ]; then
  mkdir -p "${PREFIX}/opt/angle-android"
  cp -a "${TROOT}/opt/angle-android/gl" "${PREFIX}/opt/angle-android/"
fi

# ---------- PulseAudio 模块（仅保留运行所需） ----------
echo "[*] 安装 PulseAudio 模块..."
PA_MODULES=(
  module-native-protocol-tcp.so
  module-native-protocol-unix.so
  module-native-protocol-fd.so
  module-aaudio-sink.so
  module-sles-sink.so
  module-suspend-on-idle.so
  module-null-sink.so
  module-always-sink.so
  module-cli-protocol-unix.so
  module-cli.so
  libprotocol-native.so
  libcli.so
)
for m in "${PA_MODULES[@]}"; do
  src="${TROOT}/lib/pulseaudio/modules/$m"
  if [ -e "$src" ]; then
    cp -a "$(readlink -f "$src")" "${PREFIX}/lib/pulseaudio/modules/$m"
    echo "    + modules/$m"
  fi
done

# ---------- 共享库传递闭包 ----------
echo "[*] 解析共享库依赖闭包..."
declare -A LIBS=()
resolve_libs() { # resolve_libs <elf>
  local f="$1"
  while read -r need; do
    [ -z "$need" ] && continue
    [ -n "${LIBS[$need]:-}" ] && continue
    local found
    found=$(find "${TROOT}/lib" "${TROOT}/opt" -name "$need" -type f 2>/dev/null | head -1)
    if [ -z "$found" ]; then
      found=$(find "${TROOT}/lib" -name "$need" -type l 2>/dev/null | head -1)
      [ -n "$found" ] && found=$(readlink -f "$found")
    fi
    if [ -n "$found" ] && [ -f "$found" ]; then
      LIBS[$need]="$found"
      resolve_libs "$found"
    else
      echo "    ! 未找到依赖库: $need (需要 $f)" >&2
    fi
  done < <(readelf -d "$f" 2>/dev/null | awk '/NEEDED/ {gsub(/\[|\]/,"",$5); print $5}')
}

for elf in "${PREFIX}"/bin/* "${PREFIX}"/libexec/proot/* \
           "${PREFIX}"/lib/pulseaudio/modules/*.so \
           "${PREFIX}"/opt/virglrenderer-android/lib/*.so* \
           "${PREFIX}"/opt/virglrenderer-android/libexec/* \
           "${PREFIX}"/opt/angle-android/gl/*.so; do
  [ -f "$elf" ] && resolve_libs "$elf"
done

# 一律用 cp -L 解引用：Android 打包工具链无法快照符号链接（Gradle 会报
# "not a regular file"），且 asset 里的链接在解压后也不保证保留。
for name in "${!LIBS[@]}"; do
  cp -fL "${LIBS[$name]}" "${PREFIX}/lib/${name}"
done
echo "[*] 共享库数量: ${#LIBS[@]}"

# 把 pulseaudio/modules 下的链接也实体化（同理由）
for m in "${PREFIX}"/lib/pulseaudio/modules/*; do
  [ -L "$m" ] && cp -fL "$(readlink -f "$m")" "$m" && rm -f "$m.tmp"
done

# ---------- RUNPATH 重写 ----------
# Android bionic linker 对 $ORIGIN 的支持不可靠（Termux 官方包用的是绝对路径
# /data/data/com.termux/files/usr/lib）。这里改写为 App 私有目录的绝对路径，
# 同时把 $ORIGIN 相对路径追加在后面作为兜底。
APP_PREFIX="/data/data/com.linuxpad/files/prefix"
APP_PREFIX_ALT="/data/user/0/com.linuxpad/files/prefix"

echo "[*] 重写 RUNPATH 为 App 私有目录绝对路径..."
patch_rpath() { # patch_rpath <file> <rpath>
  [ -f "$1" ] || return 0
  # loader/loader32 是静态链接的裸 ELF，没有 dynamic section，patchelf 会报错，直接跳过
  readelf -d "$1" >/dev/null 2>&1 || return 0
  readelf -d "$1" 2>/dev/null | grep -q 'Dynamic section' || return 0
  patchelf --set-rpath "$2" "$1" 2>/dev/null || echo "    ! patchelf 失败: $(basename "$1")" >&2
}

LIB_RPATH="${APP_PREFIX}/lib:${APP_PREFIX}/opt/virglrenderer-android/lib:${APP_PREFIX_ALT}/lib:\$ORIGIN/../lib"
ANGLE_RPATH="${APP_PREFIX}/opt/angle-android/gl:${APP_PREFIX}/lib:\$ORIGIN"
MODULE_RPATH="${APP_PREFIX}/lib:${APP_PREFIX}/lib/pulseaudio/modules:${APP_PREFIX_ALT}/lib:\$ORIGIN/../.."

for b in "${PREFIX}"/bin/* "${PREFIX}"/libexec/proot/*; do
  patch_rpath "$b" "$LIB_RPATH"
done
for l in "${PREFIX}"/lib/*.so*; do
  patch_rpath "$l" "$LIB_RPATH"
done
for m in "${PREFIX}"/lib/pulseaudio/modules/*.so; do
  patch_rpath "$m" "$MODULE_RPATH"
done
for v in "${PREFIX}"/opt/virglrenderer-android/lib/*.so*; do
  patch_rpath "$v" "$LIB_RPATH"
done
patch_rpath "${PREFIX}/opt/virglrenderer-android/libexec/virgl_render_server" "$LIB_RPATH"
for a in "${PREFIX}"/opt/angle-android/gl/*.so; do
  patch_rpath "$a" "$ANGLE_RPATH"
done

# ---------- 占位脚本：proot 需要 PROOT_LOADER ----------
cat > "${PREFIX}/env.sh" <<'EOS'
# LinuxPad bootstrap 运行时环境（由 App 在启动子进程时 source/export）
: "${LINUXPAD_PREFIX:=$(cd "$(dirname "$0")" && pwd)}"
export PROOT_LOADER="${LINUXPAD_PREFIX}/libexec/proot/loader"
export PROOT_LOADER_32="${LINUXPAD_PREFIX}/libexec/proot/loader32"
export LD_LIBRARY_PATH="${LINUXPAD_PREFIX}/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
EOS

echo "[*] 校验产物:"
ls -l "${PREFIX}/bin"
echo "[*] prefix 体积: $(du -sh "$PREFIX" | cut -f1)"
if [ ${#FAILED[@]} -gt 0 ]; then echo "[!] 失败包: ${FAILED[*]}" >&2; exit 2; fi
echo "[+] 完成: ${PREFIX}"
