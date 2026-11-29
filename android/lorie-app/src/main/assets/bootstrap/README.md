# LinuxPad Bootstrap Binaries (`arm64-v8a`)

将以下 5 个 `aarch64` (arm64-v8a) 原生可执行文件放入本目录 (`assets/bootstrap/`)，App 首次启动时会自动释放到私有目录 `files/bin/` 并赋予可执行权限：

1. `proot` — 必须开启 **Seccomp-BPF** 支持编译（降低 `ptrace` 拦截损耗）
2. `busybox` — 轻量静态编译版本
3. `zstd` — 支持 `-T0` 多线程解压
4. `virgl_test_server_android` — 基于 Mali 原生 GLES3 + EGL 的 VirGL 加速服务端（严禁使用 Turnip）
5. `pulseaudio` — 精简版音频服务端（含 `module-sles-sink` / `aaudio` 与 `module-native-protocol-tcp`）

> **提示**：可直接从 Termux 官方 `aarch64` 仓库提取对应 `.deb` 包中的二进制及依赖库，或使用 Android NDK `aarch64-linux-android28-clang` 静态交叉编译。
