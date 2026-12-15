package com.linuxpad;

import android.app.ActivityManager;
import android.content.Context;
import android.content.SharedPreferences;
import android.content.res.AssetManager;
import android.os.StatFs;
import android.util.Log;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.util.ArrayList;
import java.util.List;

/**
 * 负责 LinuxPad 私有目录管理、引导脚本/原生二进制释放、根文件系统解压与 PRoot 启动命令拼装。
 *
 * <p>assets 布局：
 * <pre>
 * bootstrap/prefix/bin/*         proot busybox zstd virgl_test_server_android pulseaudio ...
 * bootstrap/prefix/lib/*.so      Termux 侧共享库（RUNPATH 已改写为 $ORIGIN）
 * bootstrap/prefix/lib/pulseaudio/modules/*
 * bootstrap/prefix/libexec/proot/{loader,loader32}
 * bootstrap/prefix/opt/virglrenderer-android/...
 * bootstrap/prefix/opt/angle-android/gl/...
 * scripts/{init_rootfs.sh,launch_proot.sh}
 * </pre>
 * 释放后 prefix 位于 {@code filesDir/prefix}。
 */
public final class ContainerManager {
    private static final String TAG = "LinuxPad.Container";

    public static final String PREFS_NAME = "linuxpad_prefs";
    public static final String KEY_RESOLUTION = "resolution_preset";
    // 桌面默认 GPU 驱动: Zink -> PanVK 直连 Vulkan (见 docs/panvk-direct-vulkan.md)
    public static final String GPU_DRIVER = "zink";
    public static final String KEY_DPI = "dpi_preset";
    public static final String KEY_HIGH_REFRESH = "high_refresh_enabled";
    public static final String KEY_REFRESH_TIER = "refresh_tier";

    public static final String RES_SMOOTH = "1600x1068";
    public static final String RES_HD = "2136x1424";
    public static final String RES_NATIVE = "3200x2136";

    public interface ImportCallback {
        void onLog(String line);
        void onProgress(int percent);
        void onFinished(boolean success, String message);
    }

    private ContainerManager() {}

    /** bootstrap prefix 根目录（内含 bin/lib/libexec/opt）。 */
    public static File getPrefixDir(Context ctx) {
        return new File(ctx.getFilesDir(), "prefix");
    }

    public static File getBinDir(Context ctx) {
        return new File(getPrefixDir(ctx), "bin");
    }

    public static File getLibDir(Context ctx) {
        return new File(getPrefixDir(ctx), "lib");
    }

    public static File getScriptsDir(Context ctx) {
        return new File(ctx.getFilesDir(), "scripts");
    }

    public static File getRootfsDir(Context ctx) {
        return new File(ctx.getFilesDir(), "rootfs");
    }

    public static File getTmpDir(Context ctx) {
        return new File(ctx.getFilesDir(), "tmp");
    }

    public static boolean isRootfsInstalled(Context ctx) {
        File startDesktop = new File(getRootfsDir(ctx), "usr/local/bin/start-desktop.sh");
        File binBash = new File(getRootfsDir(ctx), "bin/bash");
        return startDesktop.exists() && binBash.exists();
    }

    public static SharedPreferences getPrefs(Context ctx) {
        return ctx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE);
    }

    public static String getResolutionPreset(Context ctx) {
        return getPrefs(ctx).getString(KEY_RESOLUTION, RES_SMOOTH);
    }

    public static void setResolutionPreset(Context ctx, String preset) {
        getPrefs(ctx).edit().putString(KEY_RESOLUTION, preset).apply();
    }

    // GPU 驱动固定为 Zink 直连 Vulkan，不再提供 VirGL/软渲染切换（见 GPU_DRIVER）。

    public static int getDpiPreset(Context ctx) {
        return getPrefs(ctx).getInt(KEY_DPI, 132);
    }

    public static void setDpiPreset(Context ctx, int dpi) {
        getPrefs(ctx).edit().putInt(KEY_DPI, dpi).apply();
    }

    public static boolean isHighRefreshEnabled(Context ctx) {
        return getRefreshTier(ctx) == 2;
    }

    public static void setHighRefreshEnabled(Context ctx, boolean enabled) {
        setRefreshTier(ctx, enabled ? 2 : 0);
    }

    /** 刷新率档位: 0=60Hz 省电, 1=120Hz 均衡, 2=144Hz 满帧(最高模式)。 */
    public static int getRefreshTier(Context ctx) {
        SharedPreferences prefs = getPrefs(ctx);
        if (prefs.contains(KEY_REFRESH_TIER)) {
            int tier = prefs.getInt(KEY_REFRESH_TIER, 2);
            return (tier >= 0 && tier <= 2) ? tier : 2;
        }
        // 从旧的布尔开关迁移
        int tier = prefs.getBoolean(KEY_HIGH_REFRESH, true) ? 2 : 0;
        prefs.edit().putInt(KEY_REFRESH_TIER, tier).apply();
        return tier;
    }

    public static void setRefreshTier(Context ctx, int tier) {
        getPrefs(ctx).edit().putInt(KEY_REFRESH_TIER, tier).apply();
    }

    /** 在运行中的容器内异步执行一条轻量命令（如 xfconf-query / 拉起终端或浏览器）。 */
    public static void runInContainerAsync(Context ctx, String bashCmd) {
        new Thread(() -> {
            try {
                File prefixDir = getPrefixDir(ctx);
                File binDir = getBinDir(ctx);
                File rootfsDir = getRootfsDir(ctx);
                File tmpDir = getTmpDir(ctx);
                List<String> cmd = new ArrayList<>();
                cmd.add(new File(binDir, "proot").getAbsolutePath());
                cmd.add("--link2symlink");
                cmd.add("-0");
                cmd.add("-r");
                cmd.add(rootfsDir.getAbsolutePath());
                cmd.add("-b"); cmd.add("/dev");
                cmd.add("-b"); cmd.add("/proc");
                cmd.add("-b"); cmd.add("/sys");
                cmd.add("-b"); cmd.add(new File(rootfsDir, "tmp").getAbsolutePath() + ":/dev/shm");
                cmd.add("-b"); cmd.add(new File(tmpDir, ".X11-unix").getAbsolutePath() + ":/tmp/.X11-unix");
                // Zink 直连 Vulkan 不再需要 VirGL socket 绑定
                cmd.add("-w"); cmd.add("/home/dev");
                cmd.add("/usr/bin/env");
                cmd.add("-i");
                cmd.add("HOME=/home/dev");
                cmd.add("USER=dev");
                cmd.add("PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin");
                cmd.add("DISPLAY=:0");
                cmd.add("LD_PRELOAD=/usr/lib/aarch64-linux-gnu/wlfixed_stub.so:/usr/local/lib/libx11_unix_fix.so");
                cmd.add("PULSE_SERVER=127.0.0.1:4713");
                cmd.add("MOZ_FAKE_NO_SANDBOX=1");
                cmd.add("GALLIUM_DRIVER=" + GPU_DRIVER);
                cmd.add("MESA_LOADER_DRIVER_OVERRIDE=zink");
                cmd.add("VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/panfrost_kbase_icd.aarch64.json");
                cmd.add("VK_LOADER_LAYERS_DISABLE=VK_LAYER_MESA_device_select");
                cmd.add("PAN_I_WANT_A_BROKEN_VULKAN_DRIVER=1");
                cmd.add("PANVK_KBASE_DEVICE=/dev/mali0");
                cmd.add("PAN_KMOD_RESTRICT_TO_BACKENDS=kbase");
                cmd.add("PANVK_KBASE_WSI_NATIVE=1");
                cmd.add("PANVK_KBASE_DRI3=raw");
                cmd.add("PAN_USE_KRAID=none");
                cmd.add("NODE_OPTIONS=--max-old-space-size=1536");
                cmd.add("LANG=zh_CN.UTF-8");
                cmd.add("/bin/bash");
                cmd.add("-c");
                cmd.add(bashCmd);

                ProcessBuilder pb = new ProcessBuilder(cmd);
                pb.environment().put("LD_LIBRARY_PATH", getLibDir(ctx).getAbsolutePath());
                pb.environment().put("PROOT_LOADER", new File(prefixDir, "libexec/proot/loader").getAbsolutePath());
                pb.environment().put("PROOT_LOADER_32", new File(prefixDir, "libexec/proot/loader32").getAbsolutePath());
                pb.environment().put("PROOT_TMP_DIR", tmpDir.getAbsolutePath());
                pb.start();
            } catch (Exception e) {
                Log.e(TAG, "runInContainerAsync failed: " + bashCmd, e);
            }
        }, "LinuxPad-Exec").start();
    }

    /** 返回私有存储可用空间（GB）。 */
    public static double getAvailableStorageGB(Context ctx) {
        StatFs stat = new StatFs(ctx.getFilesDir().getAbsolutePath());
        long bytes = stat.getAvailableBytes();
        return bytes / (1024.0 * 1024.0 * 1024.0);
    }

    /** 读取当前 Android 系统内存占用信息，用于防止 8GB 物理内存触发 LMK 强杀。 */
    public static ActivityManager.MemoryInfo getMemoryInfo(Context ctx) {
        ActivityManager am = (ActivityManager) ctx.getSystemService(Context.ACTIVITY_SERVICE);
        ActivityManager.MemoryInfo info = new ActivityManager.MemoryInfo();
        if (am != null) {
            am.getMemoryInfo(info);
        }
        return info;
    }

    /** 将 assets/bootstrap 与 assets/scripts 递归释放到私有目录并赋予 0755 执行权限。 */
    public static void ensureBootstrapExtracted(Context ctx) throws IOException {
        File prefixDir = getPrefixDir(ctx);
        File scriptsDir = getScriptsDir(ctx);
        File tmpDir = getTmpDir(ctx);
        mkdirsOrThrow(prefixDir);
        mkdirsOrThrow(scriptsDir);
        mkdirsOrThrow(tmpDir);
        mkdirsOrThrow(new File(tmpDir, ".X11-unix"));

        AssetManager am = ctx.getAssets();
        copyAssetTree(am, "bootstrap/prefix", prefixDir);
        copyAssetTree(am, "scripts", scriptsDir);
    }

    private static void mkdirsOrThrow(File dir) throws IOException {
        if (!dir.exists() && !dir.mkdirs()) {
            throw new IOException("无法创建目录: " + dir.getAbsolutePath());
        }
    }

    /**
     * 递归复制 asset 子树。AssetManager 对目录的 list() 只返回一层，
     * 因此靠"以 .so / .sh / 已知文件名结尾"判断是否为文件，否则当目录继续递归。
     */
    private static void copyAssetTree(AssetManager am, String assetPath, File targetDir) throws IOException {
        String[] children = am.list(assetPath);
        if (children == null || children.length == 0) return;
        for (String name : children) {
            String childAsset = assetPath + "/" + name;
            File outFile = new File(targetDir, name);
            String[] grandChildren = am.list(childAsset);
            if (grandChildren != null && grandChildren.length > 0) {
                mkdirsOrThrow(outFile);
                copyAssetTree(am, childAsset, outFile);
            } else {
                copyAssetFile(am, childAsset, outFile);
            }
        }
    }

    private static void copyAssetFile(AssetManager am, String assetPath, File outFile) throws IOException {
        File parent = outFile.getParentFile();
        if (parent != null) mkdirsOrThrow(parent);
        File tmpFile = new File(parent, outFile.getName() + ".tmp");
        try (InputStream in = am.open(assetPath);
             FileOutputStream out = new FileOutputStream(tmpFile)) {
            byte[] buf = new byte[65536];
            int len;
            while ((len = in.read(buf)) != -1) {
                out.write(buf, 0, len);
            }
        }
        if (!tmpFile.setExecutable(true, false)) {
            Log.w(TAG, "setExecutable failed for " + tmpFile.getAbsolutePath());
        }
        if (!tmpFile.renameTo(outFile)) {
            tmpFile.delete();
            throw new IOException("无法原子替换文件: " + outFile.getAbsolutePath());
        }
    }

    public static boolean hasRequiredBinaries(Context ctx) {
        File binDir = getBinDir(ctx);
        String[] required = {"proot", "busybox", "zstd", "virgl_test_server_android", "pulseaudio"};
        for (String name : required) {
            File f = new File(binDir, name);
            if (!f.exists() || !f.canExecute()) {
                Log.w(TAG, "缺少可执行文件: " + f.getAbsolutePath());
                return false;
            }
        }
        return true;
    }

    /** 在后台线程解压本地 *.tar.zst 镜像至私有 rootfs 目录。 */
    public static void importRootfsAsync(Context ctx, File archiveFile, ImportCallback cb) {
        new Thread(() -> {
            try {
                cb.onProgress(5);
                cb.onLog("正在释放引导脚本与解压工具...");
                ensureBootstrapExtracted(ctx);

                if (!hasRequiredBinaries(ctx)) {
                    cb.onFinished(false, "缺少内置二进制文件 (proot/busybox/zstd)，请先放入 assets/bootstrap/prefix/bin/");
                    return;
                }

                double freeGb = getAvailableStorageGB(ctx);
                cb.onLog(String.format("当前可用存储空间: %.2f GB", freeGb));
                if (freeGb < 4.0) {
                    cb.onFinished(false, "可用存储空间不足 4GB，无法安全解压 Debian 12 镜像");
                    return;
                }

                cb.onProgress(15);
                File script = new File(getScriptsDir(ctx), "init_rootfs.sh");
                ProcessBuilder pb = new ProcessBuilder(
                        "/system/bin/sh",
                        script.getAbsolutePath(),
                        getPrefixDir(ctx).getAbsolutePath(),
                        getRootfsDir(ctx).getAbsolutePath(),
                        archiveFile.getAbsolutePath()
                );
                pb.redirectErrorStream(true);
                Process p = pb.start();

                int progress = 20;
                try (BufferedReader reader = new BufferedReader(new InputStreamReader(p.getInputStream()))) {
                    String line;
                    while ((line = reader.readLine()) != null) {
                        cb.onLog(line);
                        if (progress < 95) {
                            progress += 5;
                            cb.onProgress(progress);
                        }
                    }
                }

                int code = p.waitFor();
                if (code == 0 && isRootfsInstalled(ctx)) {
                    cb.onProgress(100);
                    cb.onFinished(true, "Debian 12 黄金镜像导入成功");
                } else {
                    cb.onFinished(false, "镜像解压失败 (exit code=" + code + ")");
                }
            } catch (Exception e) {
                Log.e(TAG, "importRootfsAsync failed", e);
                cb.onFinished(false, "导入异常: " + e.getMessage());
            }
        }, "LinuxPad-Import").start();
    }

    /** 拼装 PRoot 启动命令（开启 Seccomp-BPF，伪造可写 /dev/shm）。 */
    public static List<String> buildProotCommand(Context ctx) {
        List<String> cmd = new ArrayList<>();
        cmd.add("/system/bin/sh");
        cmd.add(new File(getScriptsDir(ctx), "launch_proot.sh").getAbsolutePath());
        cmd.add(getPrefixDir(ctx).getAbsolutePath());
        cmd.add(getRootfsDir(ctx).getAbsolutePath());
        cmd.add(getTmpDir(ctx).getAbsolutePath());
        cmd.add(GPU_DRIVER);
        return cmd;
    }
}
