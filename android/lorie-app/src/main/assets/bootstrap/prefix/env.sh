# LinuxPad bootstrap 运行时环境（由 App 在启动子进程时 source/export）
: "${LINUXPAD_PREFIX:=$(cd "$(dirname "$0")" && pwd)}"
export PROOT_LOADER="${LINUXPAD_PREFIX}/libexec/proot/loader"
export PROOT_LOADER_32="${LINUXPAD_PREFIX}/libexec/proot/loader32"
export LD_LIBRARY_PATH="${LINUXPAD_PREFIX}/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
