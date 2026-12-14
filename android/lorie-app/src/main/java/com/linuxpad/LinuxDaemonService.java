package com.linuxpad;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.os.Build;
import android.os.IBinder;
import android.os.PowerManager;
import android.util.Log;

import androidx.annotation.Nullable;
import androidx.core.app.NotificationCompat;

import com.termux.x11.CmdEntryPoint;

import java.io.BufferedReader;
import java.io.File;
import java.io.InputStreamReader;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * 前台保活服务：负责 Lorie X11 + VirGL + PulseAudio + PRoot 4 进程并行拉起与退出递归清理。
 */
public class LinuxDaemonService extends Service {
    private static final String TAG = "LinuxPad.Daemon";
    private static final String CHANNEL_ID = "linuxpad_daemon";
    private static final int NOTIFICATION_ID = 9001;

    public static final String ACTION_START_CONTAINER = "com.linuxpad.ACTION_START_CONTAINER";
    public static final String ACTION_RESTART_DESKTOP = "com.linuxpad.ACTION_RESTART_DESKTOP";
    public static final String ACTION_STOP_CONTAINER = "com.linuxpad.ACTION_STOP_CONTAINER";

    private PowerManager.WakeLock wakeLock;
    private final AtomicBoolean running = new AtomicBoolean(false);
    private final List<Process> managedProcesses = new ArrayList<>();
    private Thread lorieThread;

    /**
     * 当前 PRoot 容器进程。用它的存活状态判断容器是否真的在跑，
     * 而不是只看 {@link #running} 标志——那个标志只在 stopAllProcesses() 里复位，
     * 容器进程意外死亡时会一直停在 true，导致再次启动被直接跳过（表现为黑屏/not connected）。
     */
    private static volatile Process prootProcess;

    /** 防止 onCreate 与 onResume 并发触发，导致拉起两套容器。 */
    private static final AtomicBoolean bootInFlight = new AtomicBoolean(false);

    /** 容器是否真的在运行（以 PRoot 进程存活为准）。 */
    public static boolean isContainerRunning() {
        Process p = prootProcess;
        return p != null && p.isAlive();
    }

    /** 启动容器；若已在运行则不重复启动。 */
    public static void startContainer(Context ctx) {
        Intent i = new Intent(ctx, LinuxDaemonService.class).setAction(ACTION_START_CONTAINER);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            ctx.startForegroundService(i);
        } else {
            ctx.startService(i);
        }
    }

    /** 容器没在跑才启动，避免打断正在运行的桌面。 */
    public static void ensureContainerRunning(Context ctx) {
        if (!isContainerRunning()) {
            startContainer(ctx);
        }
    }

    public static void restartDesktop(Context ctx) {
        Intent i = new Intent(ctx, LinuxDaemonService.class).setAction(ACTION_RESTART_DESKTOP);
        ctx.startService(i);
    }

    public static void stopContainer(Context ctx) {
        Intent i = new Intent(ctx, LinuxDaemonService.class).setAction(ACTION_STOP_CONTAINER);
        ctx.startService(i);
    }

    @Override
    public void onCreate() {
        super.onCreate();
        ensureChannel();
        PowerManager pm = (PowerManager) getSystemService(POWER_SERVICE);
        if (pm != null) {
            wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "LinuxPad:DaemonWakeLock");
            wakeLock.setReferenceCounted(false);
        }
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        String action = intent != null ? intent.getAction() : ACTION_START_CONTAINER;
        if (ACTION_STOP_CONTAINER.equals(action)) {
            stopAllProcesses();
            stopForeground(true);
            stopSelf();
            return START_NOT_STICKY;
        }

        startForeground(NOTIFICATION_ID, buildNotification("LinuxPad 容器运行中"));
        if (wakeLock != null && !wakeLock.isHeld()) {
            wakeLock.acquire();
        }

        if (ACTION_RESTART_DESKTOP.equals(action)) {
            if (bootInFlight.compareAndSet(false, true)) {
                new Thread(() -> {
                    try {
                        stopAllProcesses();
                        startContainerChain();
                    } finally {
                        bootInFlight.set(false);
                    }
                }, "LinuxPad-Restart").start();
            } else {
                Log.i(TAG, "Restart skipped: boot already in flight");
            }
        } else if (isContainerRunning()) {
            // 容器还活着，什么都不做，避免打断正在运行的桌面。
            Log.i(TAG, "Container already running, skip boot");
        } else if (bootInFlight.compareAndSet(false, true)) {
            // 以 PRoot 进程存活为准。running 标志只在 stopAllProcesses() 里复位，
            // 若容器进程曾异常死亡，标志会卡在 true，单看它会永久跳过启动（黑屏）。
            // bootInFlight 挡住 onCreate 与 onResume 的并发触发，避免拉起两套容器。
            running.set(true);
            new Thread(() -> {
                try {
                    startContainerChain();
                } finally {
                    bootInFlight.set(false);
                }
            }, "LinuxPad-Boot").start();
        } else {
            Log.i(TAG, "Boot already in flight, skip duplicate request");
        }
        return START_STICKY;
    }

    private void startContainerChain() {
        running.set(true);
        try {
            ContainerManager.ensureBootstrapExtracted(this);
            File binDir = ContainerManager.getBinDir(this);
            File libDir = ContainerManager.getLibDir(this);
            File tmpDir = ContainerManager.getTmpDir(this);
            String ldPath = libDir.getAbsolutePath();
            boolean useVirgl = ContainerManager.isVirglEnabled(this);

            // 1. 启动 Lorie X11 Server（复用 termux-x11 原生 libXlorie.so）
            startLorieX11IfNeeded(tmpDir);

            // 2. 启动 VirGL GPU 加速服务端（玄戒 O1 Mali 原生 GLES3 + EGL）
            if (useVirgl) {
                File virglBin = new File(binDir, "virgl_test_server_android");
                if (virglBin.exists() && virglBin.canExecute()) {
                    File virglSock = new File(tmpDir, ".virgl_test");
                    if (virglSock.exists()) virglSock.delete();
                    String virglLd = ldPath + ":" + new File(ContainerManager.getPrefixDir(this), "opt/virglrenderer-android/lib").getAbsolutePath();
                    // 不加 --no-fork: 服务端默认每个客户端 fork 一个子进程, 避免先连上的客户端
                    // (如开机时探测 GL 的桌面组件) 长期占住唯一通道, 后续 GL 应用连不上
                    ProcessBuilder virglPb = new ProcessBuilder(
                            virglBin.getAbsolutePath(),
                            "--socket-path",
                            virglSock.getAbsolutePath()
                    );
                    virglPb.environment().put("TMPDIR", tmpDir.getAbsolutePath());
                    virglPb.environment().put("LD_LIBRARY_PATH", virglLd);
                    spawnManaged("VirGL", virglPb);
                }
            }

            // 3. 启动 PulseAudio 音频服务端（127.0.0.1:4713，前台模式避免 self-execute 失败）
            File paBin = new File(binDir, "pulseaudio");
            if (paBin.exists() && paBin.canExecute()) {
                File paModules = new File(libDir, "pulseaudio/modules");
                String paLdPath = ldPath + ":" + new File(libDir, "pulseaudio").getAbsolutePath() + ":" + paModules.getAbsolutePath();
                ProcessBuilder paPb = new ProcessBuilder(
                        paBin.getAbsolutePath(),
                        "--exit-idle-time=-1",
                        "-n",
                        "-p", paModules.getAbsolutePath(),
                        "-L", "module-native-protocol-tcp auth-anonymous=1 port=4713",
                        "-L", "module-sles-sink"
                );
                paPb.environment().put("TMPDIR", tmpDir.getAbsolutePath());
                paPb.environment().put("HOME", tmpDir.getAbsolutePath());
                paPb.environment().put("LD_LIBRARY_PATH", paLdPath);
                spawnManaged("PulseAudio", paPb);
            }

            // 4. 启动 PRoot + Debian 12 XFCE4 桌面
            if (ContainerManager.isRootfsInstalled(this) && ContainerManager.hasRequiredBinaries(this)) {
                List<String> prootCmd = ContainerManager.buildProotCommand(this, useVirgl);
                ProcessBuilder prootPb = new ProcessBuilder(prootCmd);
                spawnManaged("PRoot", prootPb);
            } else {
                Log.w(TAG, "Rootfs or bootstrap binaries missing, skipping PRoot launch");
            }
        } catch (Exception e) {
            Log.e(TAG, "Failed to start container chain", e);
        }
    }

    /**
     * 探测 X server 是否真的能响应：连上 X0 socket 并发一次握手，
     * 能读到回包才算健康。线程活着但事件循环卡死时，靠 isAlive() 是发现不了的。
     */
    private boolean isXServerHealthy(File tmpDir) {
        File sock = new File(new File(tmpDir, ".X11-unix"), "X0");
        if (!sock.exists()) return false;

        try (android.net.LocalSocket ls = new android.net.LocalSocket()) {
            ls.setSoTimeout(1500);
            ls.connect(new android.net.LocalSocketAddress(
                    sock.getAbsolutePath(), android.net.LocalSocketAddress.Namespace.FILESYSTEM));

            // X11 连接请求：字节序 'l'，协议主版本 11，次版本 0，认证名/数据长度 0。
            byte[] req = {'l', 0, 11, 0, 0, 0, 0, 0, 0, 0, 0, 0};
            ls.getOutputStream().write(req);
            ls.getOutputStream().flush();

            int first = ls.getInputStream().read();
            // 1 = 连接成功；0 = 失败但 server 有应答（也算活着）。
            return first == 1 || first == 0;
        } catch (Throwable t) {
            Log.w(TAG, "X server health probe failed: " + t.getMessage());
            return false;
        }
    }

    private synchronized void startLorieX11IfNeeded(File tmpDir) {
        boolean threadAlive = lorieThread != null && lorieThread.isAlive();
        boolean xHealthy = threadAlive && isXServerHealthy(tmpDir);

        if (xHealthy) {
            CmdEntryPoint.setAppContext(this);
            CmdEntryPoint.resendStartBroadcast();
            return;
        }

        if (threadAlive) {
            // 线程还在但 X server 不响应（事件循环卡死）：只能放弃这个线程重新拉起。
            Log.w(TAG, "X server unresponsive, restarting Lorie thread");
            try {
                lorieThread.interrupt();
            } catch (Throwable ignored) {
            }
            lorieThread = null;
        }

        // Clean up stale X11 lock/socket from previous killed sessions
        File xLock = new File(tmpDir, ".X0-lock");
        if (xLock.exists()) xLock.delete();
        File xUnixDir = new File(tmpDir, ".X11-unix");
        if (!xUnixDir.exists()) xUnixDir.mkdirs();
        File xSock = new File(xUnixDir, "X0");
        if (xSock.exists()) xSock.delete();

        CmdEntryPoint.setAppContext(this);
        try {
            android.system.Os.setenv("TMPDIR", tmpDir.getAbsolutePath(), true);
            android.system.Os.setenv("XKB_CONFIG_ROOT",
                    new File(ContainerManager.getRootfsDir(this), "usr/share/X11/xkb").getAbsolutePath(), true);
        } catch (Throwable t) {
            Log.e(TAG, "Failed to set Lorie env", t);
        }
        lorieThread = new Thread(() -> {
            try {
                if (android.os.Looper.myLooper() == null) {
                    android.os.Looper.prepare();
                }
                CmdEntryPoint.main(new String[]{":0", "-ac"});
            } catch (Throwable t) {
                Log.e(TAG, "Lorie CmdEntryPoint exited", t);
            }
        }, "LinuxPad-LorieX11");
        lorieThread.start();
    }

    private void spawnManaged(String name, ProcessBuilder pb) {
        try {
            pb.redirectErrorStream(true);
            Process p = pb.start();
            if ("PRoot".equals(name)) {
                prootProcess = p;
            }
            synchronized (managedProcesses) {
                managedProcesses.add(p);
            }
            new Thread(() -> {
                try (BufferedReader br = new BufferedReader(new InputStreamReader(p.getInputStream()))) {
                    String line;
                    while ((line = br.readLine()) != null) {
                        Log.d(TAG + "." + name, line);
                    }
                } catch (Exception ignored) {
                }
            }, "Log-" + name).start();
        } catch (Exception e) {
            Log.e(TAG, "Failed to spawn " + name, e);
        }
    }

    private synchronized void stopAllProcesses() {
        running.set(false);
        prootProcess = null;
        for (Process p : managedProcesses) {
            try {
                p.destroy();
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && p.isAlive()) {
                    p.destroyForcibly();
                }
            } catch (Exception ignored) {}
        }
        managedProcesses.clear();

        // 递归清理可能残留的容器子进程
        File busybox = new File(ContainerManager.getBinDir(this), "busybox");
        if (busybox.exists() && busybox.canExecute()) {
            String[] targets = {
                    "proot", "xfce4-session", "xfwm4", "xfdesktop", "xfce4-panel", "xfsettingsd",
                    "virgl_test_server_android", "pulseaudio", "chromium", "epiphany"
            };
            for (String proc : targets) {
                try {
                    new ProcessBuilder(busybox.getAbsolutePath(), "pkill", "-9", "-f", proc).start().waitFor();
                } catch (Exception ignored) {}
            }
        }

        if (wakeLock != null && wakeLock.isHeld()) {
            wakeLock.release();
        }
    }

    private void ensureChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            NotificationManager nm = (NotificationManager) getSystemService(NOTIFICATION_SERVICE);
            if (nm != null) {
                NotificationChannel ch = new NotificationChannel(CHANNEL_ID, "LinuxPad 后台容器", NotificationManager.IMPORTANCE_LOW);
                nm.createNotificationChannel(ch);
            }
        }
    }

    private Notification buildNotification(String text) {
        PendingIntent openIntent = PendingIntent.getActivity(
                this, 0, new Intent(this, MainActivity.class),
                PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);

        PendingIntent restartIntent = PendingIntent.getService(
                this, 1, new Intent(this, LinuxDaemonService.class).setAction(ACTION_RESTART_DESKTOP),
                PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);

        PendingIntent stopIntent = PendingIntent.getService(
                this, 2, new Intent(this, LinuxDaemonService.class).setAction(ACTION_STOP_CONTAINER),
                PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);

        return new NotificationCompat.Builder(this, CHANNEL_ID)
                .setContentTitle("LinuxPad")
                .setContentText(text)
                .setSmallIcon(com.termux.x11.R.drawable.ic_x11_icon)
                .setOngoing(true)
                .setContentIntent(openIntent)
                .addAction(0, "重启桌面", restartIntent)
                .addAction(0, "彻底停止容器", stopIntent)
                .build();
    }

    @Override
    public void onDestroy() {
        stopAllProcesses();
        super.onDestroy();
    }

    @Nullable
    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }
}
